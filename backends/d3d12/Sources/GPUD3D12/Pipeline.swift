#if os(Windows)
internal import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WindowsCOM
internal import WindowsGraphics

private extension BlendFactor {
    var direct3D: D3D12_BLEND {
        switch self {
        case .zero: D3D12_BLEND_ZERO
        case .one: D3D12_BLEND_ONE
        case .sourceColor: D3D12_BLEND_SRC_COLOR
        case .oneMinusSourceColor: D3D12_BLEND_INV_SRC_COLOR
        case .sourceAlpha: D3D12_BLEND_SRC_ALPHA
        case .oneMinusSourceAlpha: D3D12_BLEND_INV_SRC_ALPHA
        case .destinationColor: D3D12_BLEND_DEST_COLOR
        case .oneMinusDestinationColor: D3D12_BLEND_INV_DEST_COLOR
        case .destinationAlpha: D3D12_BLEND_DEST_ALPHA
        case .oneMinusDestinationAlpha: D3D12_BLEND_INV_DEST_ALPHA
        }
    }
}

private extension BlendOperation {
    var direct3D: D3D12_BLEND_OP {
        switch self {
        case .add: D3D12_BLEND_OP_ADD
        case .subtract: D3D12_BLEND_OP_SUBTRACT
        case .reverseSubtract: D3D12_BLEND_OP_REV_SUBTRACT
        case .min: D3D12_BLEND_OP_MIN
        case .max: D3D12_BLEND_OP_MAX
        }
    }
}

private extension CompareOp {
    var direct3D: D3D12_COMPARISON_FUNC {
        switch self {
        case .never: D3D12_COMPARISON_FUNC_NEVER
        case .less: D3D12_COMPARISON_FUNC_LESS
        case .equal: D3D12_COMPARISON_FUNC_EQUAL
        case .lessEqual: D3D12_COMPARISON_FUNC_LESS_EQUAL
        case .greater: D3D12_COMPARISON_FUNC_GREATER
        case .notEqual: D3D12_COMPARISON_FUNC_NOT_EQUAL
        case .greaterEqual: D3D12_COMPARISON_FUNC_GREATER_EQUAL
        case .always: D3D12_COMPARISON_FUNC_ALWAYS
        }
    }
}

// The root signature gives each buffer slot a root view, b<slot> for a
// uniform buffer and u<slot> for a storage buffer, in slot order, then one
// table of t<slot> views for the sampled textures. Direct3D 12 fixes the
// front face in the pipeline state, so a pipeline holds one state for each
// winding and binding picks the current one.
@safe final class Pipeline: SubmissionResource {
    let context: Context
    var lastUse: UInt64 = 0
    let signature: D3D12.RootSignature
    let counterClockwise: D3D12.PipelineState
    let clockwise: D3D12.PipelineState
    let colorFormat: TextureFormat
    let usesDepth: Bool
    let textureMask: UInt32
    /// Buffer slots in root parameter order.
    let buffers: [Int]
    /// The texture table's root parameter, after the buffers.
    var tableParameter: UInt32 { UInt32(buffers.count) }

    init(
        _ context: Context, descriptor d: RenderPipelineDescriptor, shaders: [String: [UInt8]],
        uniforms: [Int: Int], storage: Set<Int>, sampled: Set<Int>
    ) throws(GPUError) {
        guard d.mesh == nil, d.sampleCount == 1,
            d.colorFormats == [.bgra8UnormSrgb] || d.colorFormats == [.rgba16Float],
            d.depthStencil?.stencil == nil,
            let vertex = shaders[d.vertexEntry], let fragment = shaders[d.fragmentEntry]
        else {
            throw .pipeline(
                name: d.label,
                message: "Expected single-sample BGRA8 sRGB or RGBA16F and vertex/fragment DXIL")
        }
        for code in [vertex, fragment] where !code.starts(with: Array("DXBC".utf8)) {
            throw .shaderLibrary("Invalid DXIL container")
        }
        self.context = context
        colorFormat = d.colorFormats[0]
        usesDepth = d.depthStencil != nil
        textureMask = sampled.reduce(UInt32.zero) { $0 | (1 << $1) }
        buffers = storage.union(uniforms.keys).sorted()
        signature = try Self.signature(
            context.device, label: d.label, buffers: buffers, storage: storage,
            sampled: sampled.sorted())
        counterClockwise = try Self.state(
            context.device, d, signature: signature, vertex: vertex, fragment: fragment,
            clockwise: false)
        clockwise = try Self.state(
            context.device, d, signature: signature, vertex: vertex, fragment: fragment,
            clockwise: true)
    }

    private static func signature(
        _ device: borrowing D3D12.Device, label: String, buffers: [Int], storage: Set<Int>,
        sampled: [Int]
    ) throws(GPUError) -> D3D12.RootSignature {
        var parameters: [D3D12_ROOT_PARAMETER] = unsafe []
        for slot in buffers {
            var parameter = unsafe D3D12_ROOT_PARAMETER()
            unsafe parameter.ParameterType =
                storage.contains(slot)
                ? D3D12_ROOT_PARAMETER_TYPE_UAV : D3D12_ROOT_PARAMETER_TYPE_CBV
            unsafe parameter.Descriptor = D3D12_ROOT_DESCRIPTOR(
                ShaderRegister: UInt32(slot), RegisterSpace: 0)
            unsafe parameter.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL
            unsafe parameters.append(parameter)
        }
        let ranges = sampled.enumerated().map { offset, slot in
            D3D12_DESCRIPTOR_RANGE(
                RangeType: D3D12_DESCRIPTOR_RANGE_TYPE_SRV, NumDescriptors: 1,
                BaseShaderRegister: UInt32(slot),
                RegisterSpace: 0, OffsetInDescriptorsFromTableStart: UInt32(offset))
        }
        var blob: UnsafeMutablePointer<ID3DBlob>?
        var failure: UnsafeMutablePointer<ID3DBlob>?
        let status = ranges.withUnsafeBufferPointer { ranges in
            if !ranges.isEmpty {
                var table = unsafe D3D12_ROOT_PARAMETER()
                unsafe table.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE
                unsafe table.DescriptorTable = D3D12_ROOT_DESCRIPTOR_TABLE(
                    NumDescriptorRanges: UInt32(ranges.count), pDescriptorRanges: ranges.baseAddress
                )
                unsafe table.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL
                unsafe parameters.append(table)
            }
            return parameters.withUnsafeBufferPointer { parameters in
                var desc = unsafe D3D12_ROOT_SIGNATURE_DESC(
                    NumParameters: UInt32(parameters.count), pParameters: parameters.baseAddress,
                    NumStaticSamplers: 0, pStaticSamplers: nil,
                    Flags: D3D12_ROOT_SIGNATURE_FLAG_NONE)
                return unsafe D3D12SerializeRootSignature(
                    &desc, D3D_ROOT_SIGNATURE_VERSION_1, &blob, &failure)
            }
        }
        if let failure = unsafe failure {
            let message = unsafe D3D.Blob(owning: UnsafeMutableRawPointer(failure))
            if status < 0 {
                throw .pipeline(name: label, message: "Root signature: \(message.text)")
            }
        }
        guard status >= 0, let blob = unsafe blob else {
            throw .pipeline(name: label, message: "Root signature: \(WindowsError(status))")
        }
        let serialized = unsafe D3D.Blob(owning: UnsafeMutableRawPointer(blob))
        do {
            return try unsafe device.createRootSignature(
                nodeMask: 0, blobWithRootSignature: serialized.getBufferPointer(),
                blobLengthInBytes: serialized.getBufferSize())
        } catch {
            throw .pipeline(name: label, message: "CreateRootSignature: \(error)")
        }
    }

    private static func state(
        _ device: borrowing D3D12.Device, _ d: RenderPipelineDescriptor,
        signature: borrowing D3D12.RootSignature, vertex: [UInt8], fragment: [UInt8],
        clockwise: Bool
    ) throws(GPUError) -> D3D12.PipelineState {
        var desc = unsafe D3D12_GRAPHICS_PIPELINE_STATE_DESC()
        unsafe desc.pRootSignature = signature.pointer
        unsafe desc.SampleMask = .max
        unsafe desc.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE
        unsafe desc.NumRenderTargets = 1
        unsafe desc.RTVFormats.0 = d.colorFormats[0].target
        unsafe desc.SampleDesc = DXGI_SAMPLE_DESC(Count: 1, Quality: 0)
        unsafe desc.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID
        unsafe desc.RasterizerState.CullMode =
            d.cullBack ? D3D12_CULL_MODE_BACK : D3D12_CULL_MODE_NONE
        // GPUCore names the winding as the viewport shows it, upper-left
        // origin first, which is the winding Direct3D reads.
        unsafe desc.RasterizerState.FrontCounterClockwise = WindowsBool(!clockwise)
        unsafe desc.RasterizerState.DepthClipEnable = true
        if let state = d.depthStencil {
            unsafe desc.DSVFormat = DXGI_FORMAT_D32_FLOAT
            unsafe desc.DepthStencilState.DepthEnable = true
            unsafe desc.DepthStencilState.DepthWriteMask =
                state.write ? D3D12_DEPTH_WRITE_MASK_ALL : D3D12_DEPTH_WRITE_MASK_ZERO
            unsafe desc.DepthStencilState.DepthFunc = state.compare.direct3D
        }
        var blend = D3D12_RENDER_TARGET_BLEND_DESC()
        if d.blend.color != nil || d.blend.alpha != nil {
            let color = d.blend.color ?? BlendEquation(.one, .zero)
            let alpha = d.blend.alpha ?? BlendEquation(.one, .zero)
            blend.BlendEnable = true
            blend.SrcBlend = color.source.direct3D
            blend.DestBlend = color.destination.direct3D
            blend.BlendOp = color.operation.direct3D
            blend.SrcBlendAlpha = alpha.source.direct3D
            blend.DestBlendAlpha = alpha.destination.direct3D
            blend.BlendOpAlpha = alpha.operation.direct3D
        } else {
            blend.SrcBlend = D3D12_BLEND_ONE
            blend.DestBlend = D3D12_BLEND_ZERO
            blend.BlendOp = D3D12_BLEND_OP_ADD
            blend.SrcBlendAlpha = D3D12_BLEND_ONE
            blend.DestBlendAlpha = D3D12_BLEND_ZERO
            blend.BlendOpAlpha = D3D12_BLEND_OP_ADD
        }
        blend.LogicOp = D3D12_LOGIC_OP_NOOP
        blend.RenderTargetWriteMask = UInt8(d.blend.writeMask.rawValue)
        unsafe desc.BlendState.RenderTarget.0 = blend
        // Creation reads the bytecode and keeps none of it.
        let vertexCode = UnsafeMutableRawBufferPointer.allocate(
            byteCount: vertex.count, alignment: 4)
        let fragmentCode = UnsafeMutableRawBufferPointer.allocate(
            byteCount: fragment.count, alignment: 4)
        defer {
            unsafe vertexCode.deallocate()
            unsafe fragmentCode.deallocate()
        }
        unsafe vertexCode.copyBytes(from: vertex)
        unsafe fragmentCode.copyBytes(from: fragment)
        unsafe desc.VS = unsafe D3D12_SHADER_BYTECODE(
            pShaderBytecode: vertexCode.baseAddress, BytecodeLength: UInt64(vertexCode.count))
        unsafe desc.PS = unsafe D3D12_SHADER_BYTECODE(
            pShaderBytecode: fragmentCode.baseAddress, BytecodeLength: UInt64(fragmentCode.count))
        do {
            return unsafe try device.createGraphicsPipelineState(desc: desc)
        } catch {
            throw .pipeline(name: d.label, message: "CreateGraphicsPipelineState: \(error)")
        }
    }
}

extension D3D.Blob {
    /// The blob's bytes as text, for the messages a compiler or serializer
    /// leaves in one.
    var text: String {
        let bytes = unsafe UnsafeRawBufferPointer(
            start: getBufferPointer(), count: Int(getBufferSize()))
        return unsafe String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
#endif
