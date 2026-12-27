#if os(Linux) || os(Android) || os(Windows)
internal import FrameExecution
internal import Vulkan
internal import VulkanC

/// The pipelines that draw `FrameDraws`' records.
///
/// There are few. Each depends on nothing but what a record's batch says, the
/// format drawn into and, for a conversion, the steps it takes, so they can all
/// be made before the first frame.
@safe final class CompositionPipelines {
    private struct Key: Hashable {
        let program: FrameDraws.Program
        let replaces: Bool
        let format: UInt32
        /// Of `Program.convert` alone.
        let steps: OutputConversion.Steps?
    }

    /// What the shaders read for a whole run, as they lay it out.
    struct Constants: BitwiseCopyable, Equatable {
        var scale = SIMD2<Float>()
        var levels: Float = 0
        var headroom: Float = 0
        var red = SIMD4<Float>()
        var green = SIMD4<Float>()
        var blue = SIMD4<Float>()
        var exponent: Float = 0
        var knee: Float = 0
        var curveSize: Float = 0
        var cubeSize: Float = 0
        var rampSize: Float = 0

        static let stages: VK.ShaderStageFlags = [.vertexBit, .fragmentBit]
    }

    /// Set 0 holds the image a batch reads, and set 1 a conversion's tables.
    let layout: VkOwned<VK.PipelineLayout>
    private let device: VulkanDeviceLifetime
    private let cache: VkOwned<VK.PipelineCache>
    private let modules: [String: ShaderModule]
    private let create: PFN_vkCreateGraphicsPipelines
    private let destroy: PFN_vkDestroyPipeline
    private var pipelines: [Key: Pipeline] = [:]
    /// Pipelines made since the start.
    var made: Int { pipelines.count }

    /// `cached` is what `cacheData` held in an earlier run, or empty. The
    /// driver ignores another driver's.
    init(
        _ device: VulkanDeviceLifetime, images: ImageBindings, tables: ImageBindings,
        cached: [UInt8]
    ) throws(CompositionError) {
        guard let create = unsafe device.dispatch.vkCreateGraphicsPipelines,
            let destroy = unsafe device.dispatch.vkDestroyPipeline
        else { throw .missingCommands }
        unsafe self.create = create
        unsafe self.destroy = destroy
        self.device = device
        cache = try Self.makeCache(device, cached)
        var modules: [String: ShaderModule] = [:]
        for (name, words) in CompositionShaders.spirv {
            modules[name] = try ShaderModule(device, words)
        }
        self.modules = modules
        let nested = VulkanParameters()
        defer { withExtendedLifetime(nested) {} }
        let sets = unsafe [Optional(images.layout.handle.raw), tables.layout.handle.raw]
        var constants = VkPushConstantRange()
        constants.stageFlags = Constants.stages.rawValue
        constants.size = UInt32(MemoryLayout<Constants>.size)
        var info = unsafe VkPipelineLayoutCreateInfo()
        unsafe info.setLayoutCount = UInt32(sets.count)
        unsafe info.pSetLayouts = nested.array(sets)
        unsafe info.pushConstantRangeCount = 1
        unsafe info.pPushConstantRanges = nested.copy(constants)
        guard let layout = unsafe device.createPipelineLayout(info: info) else {
            throw .outOfMemory
        }
        self.layout = layout
    }

    /// Make every pipeline that draws into an image of `format`, but those that
    /// convert.
    func prepare(_ format: VkFormat) throws(CompositionError) {
        for program in FrameDraws.Program.allCases where program != .convert {
            _ = try pipeline(program, replaces: true, into: format)
            _ = try pipeline(program, replaces: false, into: format)
        }
    }

    /// `steps` are those of a conversion.
    func pipeline(
        _ program: FrameDraws.Program, replaces: Bool, into format: VkFormat,
        steps: OutputConversion.Steps? = nil
    ) throws(CompositionError) -> VK.Pipeline {
        precondition((program == .convert) == (steps != nil), "only a conversion has steps")
        let key = Key(
            program: program, replaces: replaces, format: VK.bits(format), steps: steps)
        if let made = pipelines[key] { return made.handle.handle }
        let made = try makePipeline(program, replaces: replaces, into: format, steps: steps)
        pipelines[key] = made
        return made.handle.handle
    }

    /// What a later run can start from.
    func cacheData() -> [UInt8] {
        guard let getData = unsafe device.dispatch.vkGetPipelineCacheData else { return [] }
        var size = 0
        guard unsafe getData(device.handle, cache.handle.raw, &size, nil) == VK_SUCCESS
        else { return [] }
        var result = VK_SUCCESS
        let data = unsafe [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
            var written = buffer.count
            result = unsafe getData(
                device.handle, cache.handle.raw, &written, buffer.baseAddress)
            count = result == VK_SUCCESS ? min(written, buffer.count) : 0
        }
        return result == VK_SUCCESS ? data : []
    }

    // MARK: - Making

    private final class Pipeline {
        let handle: VkOwned<VK.Pipeline>
        init(_ handle: consuming VkOwned<VK.Pipeline>) { self.handle = handle }
    }

    private final class ShaderModule {
        let handle: VkOwned<VK.ShaderModule>

        init(_ device: VulkanDeviceLifetime, _ words: [UInt32]) throws(CompositionError) {
            guard let create = unsafe device.dispatch.vkCreateShaderModule,
                let destroy = unsafe device.dispatch.vkDestroyShaderModule
            else { throw .missingCommands }
            var made: VkShaderModule?
            let result = words.withUnsafeBufferPointer { words in
                var info = unsafe VkShaderModuleCreateInfo()
                unsafe info.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO
                unsafe info.codeSize = words.count * MemoryLayout<UInt32>.size
                unsafe info.pCode = words.baseAddress
                return unsafe create(device.handle, &info, nil, &made)
            }
            try device.check(result, .vkCreateShaderModule)
            handle = unsafe VkOwned(adopting: VK.ShaderModule(made!), device: device) {
                unsafe destroy($0, $1.raw, nil)
            }
        }
    }

    private static func makeCache(
        _ device: VulkanDeviceLifetime, _ cached: [UInt8]
    ) throws(CompositionError) -> VkOwned<VK.PipelineCache> {
        guard let create = unsafe device.dispatch.vkCreatePipelineCache,
            let destroy = unsafe device.dispatch.vkDestroyPipelineCache
        else { throw .missingCommands }
        var made: VkPipelineCache?
        let result = cached.withUnsafeBytes { bytes in
            var info = unsafe VkPipelineCacheCreateInfo()
            unsafe info.sType = VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO
            unsafe info.initialDataSize = bytes.count
            unsafe info.pInitialData = bytes.baseAddress
            return unsafe create(device.handle, &info, nil, &made)
        }
        try device.check(result, .vkCreatePipelineCache)
        return unsafe VkOwned(adopting: VK.PipelineCache(made!), device: device) {
            unsafe destroy($0, $1.raw, nil)
        }
    }

    private static func stages(
        of program: FrameDraws.Program
    ) -> (vertex: String, fragment: String) {
        switch program {
        case .quad: ("quadVertex", "quadFragment")
        case .shrunk: ("quadVertex", "shrunkFragment")
        case .shape: ("quadVertex", "shapeFragment")
        case .styled: ("styledVertex", "styledFragment")
        case .convert: ("quadVertex", "convertFragment")
        }
    }

    /// The bytes of one record `program` draws.
    static func stride(of program: FrameDraws.Program) -> Int {
        program == .styled
            ? MemoryLayout<FrameDraws.Styled>.stride : MemoryLayout<FrameDraws.Quad>.stride
    }

    private func makePipeline(
        _ program: FrameDraws.Program, replaces: Bool, into format: VkFormat,
        steps: OutputConversion.Steps?
    ) throws(CompositionError) -> Pipeline {
        let names = Self.stages(of: program)
        guard let vertex = modules[names.vertex], let fragment = modules[names.fragment] else {
            preconditionFailure("no shaders draw \(program)")
        }
        // A record is an array of four-component vectors, one attribute each.
        let stride = UInt32(Self.stride(of: program))
        let attributes = (0..<stride / 16).map {
            VkVertexInputAttributeDescription(
                location: $0, binding: 0, format: VK_FORMAT_R32G32B32A32_SFLOAT, offset: $0 * 16)
        }
        let records = VkVertexInputBindingDescription(
            binding: 0, stride: stride, inputRate: VK_VERTEX_INPUT_RATE_INSTANCE)
        // Colors are premultiplied.
        var blending = VkPipelineColorBlendAttachmentState()
        blending.blendEnable = replaces ? 0 : 1
        blending.srcColorBlendFactor = VK_BLEND_FACTOR_ONE
        blending.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
        blending.colorBlendOp = VK_BLEND_OP_ADD
        blending.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE
        blending.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
        blending.alphaBlendOp = VK_BLEND_OP_ADD
        let channels: VK.ColorComponentFlags = [.rBit, .gBit, .bBit, .aBit]
        blending.colorWriteMask = channels.rawValue

        // The call reads these through pointers.
        let nested = VulkanParameters()
        defer { withExtendedLifetime(nested) {} }
        let main = unsafe nested.array("main".utf8CString.map { $0 })
        var specialization: UnsafePointer<VkSpecializationInfo>?
        if let steps {
            // In the order of the shader's constants, each of which takes four
            // bytes.
            let values = [
                steps.encoding, steps.hasRamp ? 1 : 0, UInt32(bitPattern: steps.noiseSize),
            ]
            let entries = values.indices.map {
                VkSpecializationMapEntry(constantID: UInt32($0), offset: UInt32($0) * 4, size: 4)
            }
            var info = unsafe VkSpecializationInfo()
            unsafe info.mapEntryCount = UInt32(entries.count)
            unsafe info.pMapEntries = nested.array(entries)
            unsafe info.dataSize = values.count * 4
            unsafe info.pData = UnsafeRawPointer(nested.array(values))
            unsafe specialization = nested.copy(info)
        }
        func stage(
            _ stage: VkShaderStageFlagBits, _ module: ShaderModule
        ) -> VkPipelineShaderStageCreateInfo {
            var info = unsafe VkPipelineShaderStageCreateInfo()
            unsafe info.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO
            unsafe info.stage = stage
            unsafe info.module = module.handle.handle.raw
            unsafe info.pName = main
            return unsafe info
        }
        var input = unsafe VkPipelineVertexInputStateCreateInfo()
        unsafe input.sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO
        unsafe input.vertexBindingDescriptionCount = 1
        unsafe input.pVertexBindingDescriptions = nested.copy(records)
        unsafe input.vertexAttributeDescriptionCount = UInt32(attributes.count)
        unsafe input.pVertexAttributeDescriptions = nested.array(attributes)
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
        var samples = unsafe VkPipelineMultisampleStateCreateInfo()
        unsafe samples.sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO
        unsafe samples.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT
        var blend = unsafe VkPipelineColorBlendStateCreateInfo()
        unsafe blend.sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO
        unsafe blend.attachmentCount = 1
        unsafe blend.pAttachments = nested.copy(blending)
        let changing = [VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR]
        var dynamic = unsafe VkPipelineDynamicStateCreateInfo()
        unsafe dynamic.sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO
        unsafe dynamic.dynamicStateCount = UInt32(changing.count)
        unsafe dynamic.pDynamicStates = nested.array(changing)
        var target = unsafe VkPipelineRenderingCreateInfo()
        unsafe target.colorAttachmentCount = 1
        unsafe target.pColorAttachmentFormats = nested.copy(format)

        var stages = unsafe [
            stage(VK_SHADER_STAGE_VERTEX_BIT, vertex),
            stage(VK_SHADER_STAGE_FRAGMENT_BIT, fragment),
        ]
        unsafe stages[1].pSpecializationInfo = specialization
        var info = unsafe VkGraphicsPipelineCreateInfo()
        unsafe info.stageCount = UInt32(stages.count)
        unsafe info.pStages = nested.array(stages)
        unsafe info.pVertexInputState = nested.copy(input)
        unsafe info.pInputAssemblyState = nested.copy(assembly)
        unsafe info.pViewportState = nested.copy(viewport)
        unsafe info.pRasterizationState = nested.copy(raster)
        unsafe info.pMultisampleState = nested.copy(samples)
        unsafe info.pColorBlendState = nested.copy(blend)
        unsafe info.pDynamicState = nested.copy(dynamic)
        unsafe info.layout = layout.handle.raw
        var made: VkPipeline?
        let result = unsafe VK.withInput(&info, &target) {
            unsafe create(device.handle, cache.handle.raw, 1, $0.pointer, nil, &made)
        }
        guard result == VK_SUCCESS, let made = unsafe made else {
            // The driver may have made one and failed all the same.
            if let made = unsafe made { unsafe destroy(device.handle, made, nil) }
            try device.check(result, .vkCreateGraphicsPipelines)
            throw .outOfMemory
        }
        let destroy = unsafe destroy
        return unsafe Pipeline(
            VkOwned(adopting: VK.Pipeline(made), device: device) {
                unsafe destroy($0, $1.raw, nil)
            })
    }
}
#endif
