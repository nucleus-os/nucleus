internal import FrameExecution
internal import Metal

package enum CompositionError: Error, Equatable {
    case allocation
    case unsupportedFormat
    case missingImage
    case incompatibleImage
    case missingConversion
    case incompleteDrawable
    /// The window declined the finished frame.
    case refused
    case submissionFailed
}

/// Create the bounded pipeline set before drawing. A rectangular fill within
/// a pass is an opaque quad on Metal. Whole attachments use a load action.
struct CompositionPipelines {
    /// The functions that draw all or some of a batch.
    enum Shader: String, CaseIterable {
        /// Any quads. Each pixel looks up what its record asks for.
        case quad
        /// One quad. The GPU works out once what its record asks for.
        case lone
        /// Quads that show an image's pixels as they are, whole pixels away.
        case copy
        case glyph
        /// One quad of a color that nothing cuts.
        case fill
        case shrunk, decoded, shape, shadow, styled, descend, ascend, glass, halve, gaussian
        case enlarge, convert

        /// Whether it draws a single quad, whose record it is given.
        var isAlone: Bool {
            switch self {
            case .lone, .fill, .decoded, .descend, .ascend, .glass, .halve, .gaussian, .enlarge:
                true
            case .quad, .copy, .glyph, .shrunk, .shape, .shadow, .styled, .convert: false
            }
        }

        /// What it draws the batches of.
        var program: FrameDraws.Program {
            switch self {
            case .quad, .lone, .copy, .fill: .quad
            case .glyph: .glyph
            case .shrunk: .shrunk
            case .decoded: .decoded
            case .shape: .shape
            case .shadow: .shadow
            case .styled: .styled
            case .descend: .descend
            case .ascend: .ascend
            case .glass: .glass
            case .halve: .halve
            case .gaussian: .gaussian
            case .enlarge: .enlarge
            case .convert: .convert
            }
        }
    }

    private struct Key: Hashable {
        let format: MTLPixelFormat
        let shader: Shader
        let replaces: Bool
    }

    private var states: [Key: any MTLRenderPipelineState] = [:]
    /// The steps of a blur, which write any format.
    private var steps: [Shader: any MTLComputePipelineState] = [:]

    init(device: any MTLDevice) throws {
        let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
        let source = MTL4LibraryDescriptor()
        source.source = CompositionShaders.source
        let options = MTLCompileOptions()
        options.mathMode = .safe
        source.options = options
        let library = try compiler.makeLibrary(descriptor: source)
        func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
            let function = MTL4LibraryFunctionDescriptor()
            function.library = library
            function.name = name
            return function
        }
        for shader in Shader.allCases where shader.program.isStep {
            let descriptor = MTL4ComputePipelineDescriptor()
            descriptor.label = "composition \(shader.rawValue)"
            descriptor.computeFunctionDescriptor = function(shader.rawValue + "Step")
            steps[shader] = try compiler.makeComputePipelineState(
                descriptor: descriptor, compilerTaskOptions: nil)
        }
        for shader in Shader.allCases where !shader.program.isStep {
            let descriptor = MTL4RenderPipelineDescriptor()
            descriptor.label = "composition \(shader.rawValue)"
            let input: Shader =
                switch shader {
                case .copy, .glyph, .styled, .decoded: shader
                default: .quad
                }
            descriptor.vertexFunctionDescriptor = function(input.rawValue + "Vertex")
            let color = descriptor.colorAttachments[0]!
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            for format in [MTLPixelFormat.bgra8Unorm, .rgba16Float] {
                color.pixelFormat = format
                for replaces in [true, false] where shader.program.draws(replacing: replaces) {
                    color.blendingState = replaces ? .disabled : .enabled
                    let hasOwn =
                        replaces && (shader == .quad || shader == .lone || shader == .fill)
                    let fragment = shader == .glyph ? Shader.copy : shader
                    descriptor.fragmentFunctionDescriptor = function(
                        fragment.rawValue + (hasOwn ? "ReplacingFragment" : "Fragment"))
                    let key = Key(format: format, shader: shader, replaces: replaces)
                    states[key] = try compiler.makeRenderPipelineState(
                        descriptor: descriptor, compilerTaskOptions: nil)
                }
            }
        }
    }

    func state(
        _ shader: Shader, replacing: Bool, into format: MTLPixelFormat
    ) throws -> any MTLRenderPipelineState {
        let key = Key(format: format, shader: shader, replaces: replacing)
        guard let state = states[key] else { throw CompositionError.unsupportedFormat }
        return state
    }

    func step(_ shader: Shader) -> any MTLComputePipelineState {
        guard let state = steps[shader] else { preconditionFailure("\(shader) is no step") }
        return state
    }
}
