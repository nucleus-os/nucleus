internal import FrameExecution
internal import WebGPUC

/// The pipelines that draw the records of `FrameDraws`, for one device.
///
/// A browser compiles a pipeline when a frame first draws with it, unless it
/// was asked to beforehand. So those that most pages need are asked for as
/// soon as there is a device, and compile beside the first frames. A frame that
/// comes before its pipeline has it made at once.
final class CompositionPipelines {
    private struct Key: Hashable {
        let program: FrameDraws.Program
        let replaces: Bool
        let format: WGPUTextureFormat.RawValue
    }

    /// Group 0 is what a draw samples, group 1 the threshold map and group 2
    /// what a pass has for all of its draws.
    let image: WGPUBindGroupLayout
    let noise: WGPUBindGroupLayout
    let pass: WGPUBindGroupLayout
    /// The bytes of `Pass` in the shaders.
    static let passBytes = 96

    private let device: WGPUDevice
    private let layout: WGPUPipelineLayout
    private var modules: [String: WGPUShaderModule] = [:]
    private var states: [Key: WGPURenderPipeline] = [:]

    init(device: WGPUDevice) {
        wgpuDeviceAddRef(device)
        self.device = device
        var texture = WGPUBindGroupLayoutEntry()
        texture.binding = 0
        texture.visibility = WGPUShaderStage_Fragment
        texture.texture.sampleType = WGPUTextureSampleType_Float
        texture.texture.viewDimension = WGPUTextureViewDimension_2D
        var sampler = WGPUBindGroupLayoutEntry()
        sampler.binding = 1
        sampler.visibility = WGPUShaderStage_Fragment
        sampler.sampler.type = WGPUSamplerBindingType_Filtering
        var values = WGPUBindGroupLayoutEntry()
        values.binding = 0
        values.visibility = WGPUShaderStage_Vertex
        values.buffer.type = WGPUBufferBindingType_Uniform
        values.buffer.hasDynamicOffset = 1
        values.buffer.minBindingSize = UInt64(Self.passBytes)
        image = Self.group([texture, sampler], on: device)
        noise = Self.group([texture], on: device)
        pass = Self.group([values], on: device)
        let groups: [WGPUBindGroupLayout?] = [image, noise, pass]
        layout = groups.withUnsafeBufferPointer { groups in
            var info = WGPUPipelineLayoutDescriptor()
            info.bindGroupLayoutCount = groups.count
            info.bindGroupLayouts = groups.baseAddress
            return wgpuDeviceCreatePipelineLayout(device, &info)
        }
    }

    deinit {
        for state in states.values { wgpuRenderPipelineRelease(state) }
        for module in modules.values { wgpuShaderModuleRelease(module) }
        wgpuPipelineLayoutRelease(layout)
        for group in [image, noise, pass] { wgpuBindGroupLayoutRelease(group) }
        wgpuDeviceRelease(device)
    }

    private static func group(
        _ entries: [WGPUBindGroupLayoutEntry], on device: WGPUDevice
    ) -> WGPUBindGroupLayout {
        entries.withUnsafeBufferPointer { entries in
            var info = WGPUBindGroupLayoutDescriptor()
            info.entryCount = entries.count
            info.entries = entries.baseAddress
            return wgpuDeviceCreateBindGroupLayout(device, &info)
        }
    }

    // MARK: - Pipelines

    /// Have the browser compile those that draw into images of `format`,
    /// without holding up anything.
    func warm(for format: WGPUTextureFormat) {
        for program in FrameDraws.Program.allCases where Self.fragment(of: program) != nil {
            for replaces in [true, false] where program.draws(replacing: replaces) {
                let key = Key(program: program, replaces: replaces, format: format.rawValue)
                guard program != .fill, states[key] == nil else { continue }
                describe(key) { descriptor in
                    var info = WGPUCreateRenderPipelineAsyncCallbackInfo()
                    info.mode = WGPUCallbackMode_AllowSpontaneous
                    info.userdata1 = Unmanaged.passRetained(Warming(self, key)).toOpaque()
                    info.callback = { status, state, _, warming, _ in
                        let warming = Unmanaged<Warming>.fromOpaque(warming!).takeRetainedValue()
                        guard status == WGPUCreatePipelineAsyncStatus_Success, let state else {
                            // Whatever draws with it makes it, and reports why not.
                            return
                        }
                        warming.owner.finish(state, for: warming.key)
                    }
                    _ = wgpuDeviceCreateRenderPipelineAsync(device, descriptor, info)
                }
            }
        }
    }

    private final class Warming {
        let owner: CompositionPipelines
        let key: Key
        init(_ owner: CompositionPipelines, _ key: Key) {
            self.owner = owner
            self.key = key
        }
    }

    private func finish(_ state: WGPURenderPipeline, for key: Key) {
        if let known = states.updateValue(state, forKey: key) { wgpuRenderPipelineRelease(known) }
    }

    /// Nil for a program that nothing in a browser draws with.
    func state(
        _ program: FrameDraws.Program, replacing: Bool, into format: WGPUTextureFormat
    ) -> WGPURenderPipeline? {
        // A fill that a clear could not serve is a quad without an image.
        let program = program == .fill ? .quad : program
        let key = Key(program: program, replaces: replacing, format: format.rawValue)
        if let known = states[key] { return known }
        guard Self.fragment(of: program) != nil else { return nil }
        let made: WGPURenderPipeline = describe(key) {
            wgpuDeviceCreateRenderPipeline(device, $0)
        }
        states[key] = made
        return made
    }

    private static func fragment(of program: FrameDraws.Program) -> String? {
        switch program {
        case .fill, .quad: "quadFragment"
        case .shrunk: "shrunkFragment"
        case .shape: "shapeFragment"
        case .shadow: "shadowFragment"
        case .styled: "styledFragment"
        case .descend: "descendFragment"
        case .ascend: "ascendFragment"
        case .glass: "glassFragment"
        case .halve: "halveFragment"
        case .gaussian: "gaussianFragment"
        case .enlarge: "enlargeFragment"
        case .glyph, .decoded, .convert: nil
        }
    }

    private func module(_ entry: String) -> WGPUShaderModule {
        if let known = modules[entry] { return known }
        guard let source = CompositionShaders.wgsl[entry] else {
            preconditionFailure("no shader \(entry)")
        }
        let made: WGPUShaderModule = source.withStringView { code in
            var wgsl = WGPUShaderSourceWGSL()
            wgsl.chain.sType = WGPUSType_ShaderSourceWGSL
            wgsl.code = code
            // The browser reads the whole structure through its first field.
            return withUnsafeMutablePointer(to: &wgsl) { wgsl in
                wgsl.withMemoryRebound(to: WGPUChainedStruct.self, capacity: 1) { chain in
                    var info = WGPUShaderModuleDescriptor()
                    info.nextInChain = chain
                    return wgpuDeviceCreateShaderModule(device, &info)
                }
            }
        }
        modules[entry] = made
        return made
    }

    /// The bytes of a record are vectors of four floats, one attribute each.
    private func describe<R>(
        _ key: Key, _ body: (UnsafePointer<WGPURenderPipelineDescriptor>) -> R
    ) -> R {
        let stride = key.program.recordStride
        let attributes = (0..<(stride / 16)).map { index in
            var attribute = WGPUVertexAttribute()
            attribute.format = WGPUVertexFormat_Float32x4
            attribute.offset = UInt64(index * 16)
            attribute.shaderLocation = UInt32(index)
            return attribute
        }
        let vertexEntry = key.program == .styled ? "styledVertex" : "quadVertex"
        let fragmentEntry = Self.fragment(of: key.program)!
        let (vertexModule, fragmentModule) = (module(vertexEntry), module(fragmentEntry))
        let over = WGPUBlendComponent(
            operation: WGPUBlendOperation_Add, srcFactor: WGPUBlendFactor_One,
            dstFactor: WGPUBlendFactor_OneMinusSrcAlpha)
        return attributes.withUnsafeBufferPointer { attributes in
            var buffer = WGPUVertexBufferLayout()
            buffer.stepMode = WGPUVertexStepMode_Instance
            buffer.arrayStride = UInt64(stride)
            buffer.attributeCount = attributes.count
            buffer.attributes = attributes.baseAddress
            var blend = WGPUBlendState(color: over, alpha: over)
            return vertexEntry.withStringView { vertexEntry in
                fragmentEntry.withStringView { fragmentEntry in
                    "2".withStringView { noiseSize in
                        withUnsafePointer(to: &blend) { blend in
                            var constant = WGPUConstantEntry()
                            constant.key = noiseSize
                            constant.value = Double(FinalPassParameters.Table.noise.size)
                            var target = WGPUColorTargetState()
                            target.format = WGPUTextureFormat(rawValue: key.format)
                            target.blend = key.replaces ? nil : blend
                            target.writeMask = WGPUColorWriteMask_All
                            return withUnsafePointer(to: &target) { target in
                                withUnsafePointer(to: &constant) { constant in
                                    withUnsafePointer(to: &buffer) { buffer in
                                        var fragment = WGPUFragmentState()
                                        fragment.module = fragmentModule
                                        fragment.entryPoint = fragmentEntry
                                        fragment.targetCount = 1
                                        fragment.targets = target
                                        if key.program == .glass {
                                            fragment.constantCount = 1
                                            fragment.constants = constant
                                        }
                                        return withUnsafePointer(to: &fragment) { fragment in
                                            var info = WGPURenderPipelineDescriptor()
                                            info.layout = layout
                                            info.vertex.module = vertexModule
                                            info.vertex.entryPoint = vertexEntry
                                            info.vertex.bufferCount = 1
                                            info.vertex.buffers = buffer
                                            info.primitive.topology =
                                                WGPUPrimitiveTopology_TriangleStrip
                                            info.multisample.count = 1
                                            info.multisample.mask = .max
                                            info.fragment = fragment
                                            return body(&info)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

extension String {
    /// The string as WebGPU takes it, valid during `body`.
    func withStringView<R>(_ body: (WGPUStringView) -> R) -> R {
        var copy = self
        return copy.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) {
                body(WGPUStringView(data: $0.baseAddress, length: $0.count))
            }
        }
    }
}
