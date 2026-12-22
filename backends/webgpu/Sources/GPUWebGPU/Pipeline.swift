internal import GPUCore
internal import WebGPUC

private extension BlendFactor {
    var webGPU: WGPUBlendFactor {
        switch self {
        case .zero: WGPUBlendFactor_Zero
        case .one: WGPUBlendFactor_One
        case .sourceColor: WGPUBlendFactor_Src
        case .oneMinusSourceColor: WGPUBlendFactor_OneMinusSrc
        case .sourceAlpha: WGPUBlendFactor_SrcAlpha
        case .oneMinusSourceAlpha: WGPUBlendFactor_OneMinusSrcAlpha
        case .destinationColor: WGPUBlendFactor_Dst
        case .oneMinusDestinationColor: WGPUBlendFactor_OneMinusDst
        case .destinationAlpha: WGPUBlendFactor_DstAlpha
        case .oneMinusDestinationAlpha: WGPUBlendFactor_OneMinusDstAlpha
        }
    }
}

private extension BlendOperation {
    var webGPU: WGPUBlendOperation {
        switch self {
        case .add: WGPUBlendOperation_Add
        case .subtract: WGPUBlendOperation_Subtract
        case .reverseSubtract: WGPUBlendOperation_ReverseSubtract
        case .min: WGPUBlendOperation_Min
        case .max: WGPUBlendOperation_Max
        }
    }
}

private extension CompareOp {
    var webGPU: WGPUCompareFunction {
        switch self {
        case .never: WGPUCompareFunction_Never
        case .less: WGPUCompareFunction_Less
        case .equal: WGPUCompareFunction_Equal
        case .lessEqual: WGPUCompareFunction_LessEqual
        case .greater: WGPUCompareFunction_Greater
        case .notEqual: WGPUCompareFunction_NotEqual
        case .greaterEqual: WGPUCompareFunction_GreaterEqual
        case .always: WGPUCompareFunction_Always
        }
    }
}

private extension BlendEquation {
    var webGPU: WGPUBlendComponent {
        WGPUBlendComponent(
            operation: operation.webGPU, srcFactor: source.webGPU, dstFactor: destination.webGPU)
    }
}

/// Shaders and the layout of group zero, which every state of the pipeline
/// shares. WebGPU fixes the winding and the topology in a pipeline, so each
/// combination a draw uses is made once.
final class Pipeline {
    struct Variant: Hashable {
        var clockwise = false
        /// Triangle strips name their index type. Lists leave it nil.
        var strip = false
        var stripIndex: IndexType?
    }

    let descriptor: RenderPipelineDescriptor
    let textureMask: UInt32
    let bindings: WGPUBindGroupLayout
    private let layout: WGPUPipelineLayout
    private let vertex: WGPUShaderModule
    private let fragment: WGPUShaderModule
    private var variants: [Variant: WGPURenderPipeline] = [:]

    var colorFormat: TextureFormat { descriptor.colorFormats[0] }
    var usesDepth: Bool { descriptor.depthStencil != nil }

    init(
        _ context: Context, descriptor d: RenderPipelineDescriptor, shaders: [String: String],
        uniforms: [Int: Int], storage: Set<Int>, sampled: Set<Int>
    ) throws(GPUError) {
        guard d.mesh == nil, d.sampleCount == 1,
            d.colorFormats == [.rgba8UnormSrgb] || d.colorFormats == [.rgba16Float],
            d.depthStencil?.stencil == nil,
            let vertexSource = shaders[d.vertexEntry],
            let fragmentSource = shaders[d.fragmentEntry]
        else {
            throw .pipeline(
                name: d.label,
                message: "Expected single-sample RGBA8 sRGB or RGBA16F and vertex/fragment WGSL")
        }
        var entries: [WGPUBindGroupLayoutEntry] = []
        for slot in storage.union(uniforms.keys).sorted() {
            var entry = WGPUBindGroupLayoutEntry()
            entry.binding = UInt32(slot)
            entry.visibility = WGPUShaderStage_Vertex | WGPUShaderStage_Fragment
            entry.buffer.type =
                storage.contains(slot)
                ? WGPUBufferBindingType_ReadOnlyStorage : WGPUBufferBindingType_Uniform
            entries.append(entry)
        }
        for slot in sampled.sorted() {
            var entry = WGPUBindGroupLayoutEntry()
            entry.binding = UInt32(slot)
            entry.visibility = WGPUShaderStage_Fragment
            // Shaders load texels without a sampler, from color and depth alike.
            entry.texture.sampleType = WGPUTextureSampleType_UnfilterableFloat
            entry.texture.viewDimension = WGPUTextureViewDimension_2D
            entries.append(entry)
        }
        context.openScope()
        defer { context.closeScope(d.label) }
        let bindings = entries.withUnsafeBufferPointer { entries in
            var info = WGPUBindGroupLayoutDescriptor()
            info.entryCount = entries.count
            info.entries = entries.baseAddress
            return wgpuDeviceCreateBindGroupLayout(context.device, &info)!
        }
        var group: WGPUBindGroupLayout? = bindings
        layout = withUnsafePointer(to: &group) { group in
            var info = WGPUPipelineLayoutDescriptor()
            info.bindGroupLayoutCount = 1
            info.bindGroupLayouts = group
            return wgpuDeviceCreatePipelineLayout(context.device, &info)!
        }
        self.bindings = bindings
        vertex = Self.module(context, d.vertexEntry, vertexSource)
        fragment = Self.module(context, d.fragmentEntry, fragmentSource)
        descriptor = d
        textureMask = sampled.reduce(UInt32.zero) { $0 | (1 << $1) }
        // Report a pipeline the browser refuses while the view still prepares.
        _ = state(Variant(), context)
    }

    deinit {
        for state in variants.values { wgpuRenderPipelineRelease(state) }
        wgpuShaderModuleRelease(vertex)
        wgpuShaderModuleRelease(fragment)
        wgpuPipelineLayoutRelease(layout)
        wgpuBindGroupLayoutRelease(bindings)
    }

    private static func module(_ context: Context, _ name: String, _ source: String)
        -> WGPUShaderModule
    {
        source.withStringView { code in
            name.withStringView { label in
                var wgsl = WGPUShaderSourceWGSL()
                wgsl.chain.sType = WGPUSType_ShaderSourceWGSL
                wgsl.code = code
                // The browser reads the whole structure through its first field.
                return withUnsafeMutablePointer(to: &wgsl) { wgsl in
                    wgsl.withMemoryRebound(to: WGPUChainedStruct.self, capacity: 1) { chain in
                        var info = WGPUShaderModuleDescriptor()
                        info.nextInChain = chain
                        info.label = label
                        return wgpuDeviceCreateShaderModule(context.device, &info)!
                    }
                }
            }
        }
    }

    /// The caller holds an error scope open.
    func state(_ variant: Variant, _ context: Context) -> WGPURenderPipeline {
        if let state = variants[variant] { return state }
        let d = descriptor
        var blend = WGPUBlendState(
            color: (d.blend.color ?? BlendEquation(.one, .zero)).webGPU,
            alpha: (d.blend.alpha ?? BlendEquation(.one, .zero)).webGPU)
        let blends = d.blend.color != nil || d.blend.alpha != nil
        var depth = WGPUDepthStencilState()
        if let state = d.depthStencil {
            depth.format = WGPUTextureFormat_Depth32Float
            depth.depthWriteEnabled = state.write ? WGPUOptionalBool_True : WGPUOptionalBool_False
            depth.depthCompare = state.compare.webGPU
        }
        let state = withUnsafePointer(to: &blend) { blend in
            withUnsafePointer(to: &depth) { depth in
                var target = WGPUColorTargetState()
                target.format = d.colorFormats[0].webGPU
                target.blend = blends ? blend : nil
                target.writeMask = WGPUColorWriteMask(d.blend.writeMask.rawValue)
                return withUnsafePointer(to: &target) { target in
                    d.vertexEntry.withStringView { vertexEntry in
                        d.fragmentEntry.withStringView { fragmentEntry in
                            d.label.withStringView { label in
                                var fragment = WGPUFragmentState()
                                fragment.module = self.fragment
                                fragment.entryPoint = fragmentEntry
                                fragment.targetCount = 1
                                fragment.targets = target
                                return withUnsafePointer(to: &fragment) { fragment in
                                    var info = WGPURenderPipelineDescriptor()
                                    info.label = label
                                    info.layout = layout
                                    info.vertex.module = vertex
                                    info.vertex.entryPoint = vertexEntry
                                    info.primitive.topology =
                                        variant.strip
                                        ? WGPUPrimitiveTopology_TriangleStrip
                                        : WGPUPrimitiveTopology_TriangleList
                                    if let index = variant.stripIndex {
                                        info.primitive.stripIndexFormat = index.webGPU
                                    }
                                    info.primitive.frontFace =
                                        variant.clockwise ? WGPUFrontFace_CW : WGPUFrontFace_CCW
                                    info.primitive.cullMode =
                                        d.cullBack ? WGPUCullMode_Back : WGPUCullMode_None
                                    info.depthStencil = d.depthStencil == nil ? nil : depth
                                    info.multisample.count = 1
                                    info.multisample.mask = .max
                                    info.fragment = fragment
                                    return wgpuDeviceCreateRenderPipeline(context.device, &info)!
                                }
                            }
                        }
                    }
                }
            }
        }
        variants[variant] = state
        return state
    }
}

extension IndexType {
    var webGPU: WGPUIndexFormat {
        self == .uint32 ? WGPUIndexFormat_Uint32 : WGPUIndexFormat_Uint16
    }
}
