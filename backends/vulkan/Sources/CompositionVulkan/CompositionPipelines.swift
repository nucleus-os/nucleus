#if os(Linux) || os(Android) || os(Windows)
package import FrameExecution
internal import BitmeadowSynchronization
internal import Vulkan
package import VulkanC

/// The pipelines that draw `FrameDraws`' records.
///
/// There are few. Each depends on nothing but what a record's batch says, the
/// format drawn into and, for a conversion, the steps it takes, so they can be
/// made before the first frame, by a `PipelinePreparation`. The thread that
/// records frames makes any other when it first needs it.
final class CompositionPipelines {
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

    let maker: PipelineMaker
    private var pipelines: [PipelineMaker.Key: PipelineMaker.Pipeline] = [:]
    /// What frames had to wait for since somebody last asked.
    private var late: [String] = []

    init(_ maker: PipelineMaker) { self.maker = maker }

    /// `steps` are those of a conversion. `video` is what the pipeline reads an
    /// image of luma and chroma through.
    func pipeline(
        _ program: FrameDraws.Program, replaces: Bool, into format: VkFormat,
        steps: OutputConversion.Steps? = nil, reading video: VideoSampling? = nil
    ) throws(CompositionError) -> VK.Pipeline {
        precondition((program == .convert) == (steps != nil), "only a conversion has steps")
        precondition(video == nil || program == .decoded, "\(program) reads no video")
        let key = PipelineMaker.Key(
            program: program, replaces: replaces, format: VK.bits(format), steps: steps,
            video: video?.conversion)
        if let made = pipelines[key] { return made.handle.handle }
        let pipeline: PipelineMaker.Pipeline
        if let prepared = maker.takePrepared(key) {
            pipeline = prepared
        } else {
            pipeline = try maker.make(key, layout: video?.layout.handle)
            late.append(
                """
                composition \(program)\(video == nil ? "" : " video")\
                \(replaces ? "" : ", blended") into \(key.format)
                """)
        }
        pipelines[key] = pipeline
        return pipeline.handle.handle
    }

    /// Name the pipelines made for the frames since the last call.
    func takeLate() -> [String] {
        defer { late.removeAll() }
        return late
    }
}

/// Makes a composer's pipelines ahead of its frames, on whichever thread.
package struct PipelinePreparation: Sendable {
    let maker: PipelineMaker
    let formats: [VkFormat]
    private(set) var conversions: Set<PipelineMaker.Key> = []

    /// Conversions replace the destination. Only prepare the variants this
    /// host can request, independent of primaries, exponent and table contents.
    package mutating func includeConversion(
        _ transfer: FinalPassParameters.Transfer, hasRamp: Bool, into format: VkFormat
    ) {
        conversions.insert(
            PipelineMaker.Key(
                program: .convert, replaces: true, format: VK.bits(format),
                steps: .init(encoding: transfer, hasRamp: hasRamp)))
    }

    /// Make all of them. Returns how many there are. The first frame that needs
    /// one that fails makes it again, and says why.
    @discardableResult
    package func run() -> Int {
        let draws = formats.reduce(0) { $0 + maker.prepare($1) }
        return draws + conversions.count(where: maker.prepare)
    }

    /// What a later run can make its pipelines from.
    package func cacheData() -> [UInt8] { maker.cacheData() }
}

/// Makes pipelines for frames, and for the thread that prepares them.
///
/// Whoever makes one writes nothing here but what `state` locks. The device
/// synchronizes its pipeline cache itself, and the rest stays as it was made.
@safe final class PipelineMaker: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        let program: FrameDraws.Program
        let replaces: Bool
        let format: UInt32
        /// Of `Program.convert` alone.
        var steps: OutputConversion.Steps?
        /// How the image it reads is, if of luma and chroma.
        var video: VulkanYCbCrConversion?
    }

    /// Nothing but its last owner uses the handle to destroy it.
    final class Pipeline: @unchecked Sendable {
        let handle: VkOwned<VK.Pipeline>
        init(_ handle: consuming VkOwned<VK.Pipeline>) { self.handle = handle }
    }

    private struct State {
        /// Those that no frame has needed yet.
        var prepared: [Key: Pipeline] = [:]
        var made = 0
    }

    /// Set 0 holds the image a batch reads, and set 1 a conversion's tables.
    let layout: VkOwned<VK.PipelineLayout>
    private let device: VulkanDeviceLifetime
    private let cache: VkOwned<VK.PipelineCache>
    private let modules: [String: ShaderModule]
    private let create: PFN_vkCreateGraphicsPipelines
    private let destroy: PFN_vkDestroyPipeline
    private let state = Lock(State())

    /// Pipelines made since the start.
    var made: Int { state.withLock { $0.made } }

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
        layout = try Self.makeLayout(device, images: images, tables: tables)
    }

    static func makeLayout(
        _ device: VulkanDeviceLifetime, images: ImageBindings, tables: ImageBindings
    ) throws(CompositionError) -> VkOwned<VK.PipelineLayout> {
        let nested = VulkanParameters()
        defer { withExtendedLifetime(nested) {} }
        let sets = unsafe [Optional(images.layout.handle.raw), tables.layout.handle.raw]
        var constants = VkPushConstantRange()
        constants.stageFlags = CompositionPipelines.Constants.stages.rawValue
        constants.size = UInt32(MemoryLayout<CompositionPipelines.Constants>.size)
        var info = unsafe VkPipelineLayoutCreateInfo()
        unsafe info.setLayoutCount = UInt32(sets.count)
        unsafe info.pSetLayouts = nested.array(sets)
        unsafe info.pushConstantRangeCount = 1
        unsafe info.pPushConstantRanges = nested.copy(constants)
        guard let layout = unsafe device.createPipelineLayout(info: info) else {
            throw .outOfMemory
        }
        return layout
    }

    /// Make every pipeline that draws into an image of `format`, but those that
    /// convert, whose steps follow from a display, or read video, whose layout
    /// follows from its encoding. Returns how many are made.
    func prepare(_ format: VkFormat) -> Int {
        var count = 0
        for program in FrameDraws.Program.allCases
        where program != .convert && Self.stages(of: program) != nil {
            for replaces in [true, false] where program.draws(replacing: replaces) {
                let key = Key(program: program, replaces: replaces, format: VK.bits(format))
                if prepare(key) { count += 1 }
            }
        }
        return count
    }

    func prepare(_ key: Key) -> Bool {
        guard let pipeline = try? make(key) else { return false }
        state.withLock { $0.prepared[key] = pipeline }
        return true
    }

    /// The pipeline that was prepared for `key`, if one was.
    func takePrepared(_ key: Key) -> Pipeline? {
        state.withLock { $0.prepared.removeValue(forKey: key) }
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

    /// Nil for a program that takes no shader.
    private static func stages(
        of program: FrameDraws.Program
    ) -> (vertex: String, fragment: String)? {
        switch program {
        case .fill: nil
        case .quad: ("quadVertex", "quadFragment")
        case .glyph: ("glyphVertex", "glyphFragment")
        case .shrunk: ("quadVertex", "shrunkFragment")
        case .decoded: ("decodedVertex", "decodedFragment")
        case .shape: ("quadVertex", "shapeFragment")
        case .shadow: ("quadVertex", "shadowFragment")
        case .descend: ("quadVertex", "descendFragment")
        case .ascend: ("quadVertex", "ascendFragment")
        case .glass: ("quadVertex", "glassFragment")
        case .halve: ("quadVertex", "halveFragment")
        case .gaussian: ("quadVertex", "gaussianFragment")
        case .enlarge: ("quadVertex", "enlargeFragment")
        case .styled: ("styledVertex", "styledFragment")
        case .convert: ("quadVertex", "convertFragment")
        }
    }

    /// `videoLayout` is that of `key.video`, if it has one.
    func make(
        _ key: Key, layout videoLayout: VK.PipelineLayout? = nil
    ) throws(CompositionError) -> Pipeline {
        precondition((key.video == nil) == (videoLayout == nil), "video has a layout of its own")
        guard let names = Self.stages(of: key.program), let vertex = modules[names.vertex],
            let fragment = modules[key.video == nil ? names.fragment : "videoFragment"]
        else { preconditionFailure("no shaders draw \(key.program)") }
        let stride = UInt32(key.program.recordStride)
        let attributes: [VkVertexInputAttributeDescription]
        if key.program == .glyph {
            attributes = [
                .init(location: 0, binding: 0, format: VK_FORMAT_R32G32_SINT, offset: 0),
                .init(location: 1, binding: 0, format: VK_FORMAT_R16G16B16A16_UINT, offset: 8),
            ]
        } else {
            attributes = (0..<stride / 16).map {
                VkVertexInputAttributeDescription(
                    location: $0, binding: 0, format: VK_FORMAT_R32G32B32A32_SFLOAT, offset: $0 * 16
                )
            }
        }
        let records = VkVertexInputBindingDescription(
            binding: 0, stride: stride, inputRate: VK_VERTEX_INPUT_RATE_INSTANCE)
        // Colors are premultiplied.
        var blending = VkPipelineColorBlendAttachmentState()
        blending.blendEnable = key.replaces ? 0 : 1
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
        if key.steps != nil || key.program == .glass {
            // In the order of the shader's constants, each of which takes four
            // bytes. A material knows only the last.
            let values = [
                key.steps?.encoding.rawValue ?? 0, key.steps?.hasRamp == true ? 1 : 0,
                UInt32(FinalPassParameters.Table.noise.width),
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
        unsafe target.pColorAttachmentFormats = nested.copy(
            VkFormat(rawValue: .init(key.format)))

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
        unsafe info.layout = (videoLayout ?? layout.handle).raw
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
        state.withLock { $0.made += 1 }
        let destroy = unsafe destroy
        return unsafe Pipeline(
            VkOwned(adopting: VK.Pipeline(made), device: device) {
                unsafe destroy($0, $1.raw, nil)
            })
    }
}
#endif
