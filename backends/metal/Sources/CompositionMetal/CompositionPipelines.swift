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
    private struct Key: Hashable {
        let format: MTLPixelFormat
        let program: FrameDraws.Program
        let replaces: Bool
    }

    private var states: [Key: any MTLRenderPipelineState] = [:]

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
        for program in FrameDraws.Program.allCases where program != .fill {
            let name: String
            switch program {
            case .quad: name = "quad"
            case .shape: name = "shape"
            case .styled: name = "styled"
            case .shrunk: name = "shrunk"
            case .convert: name = "convert"
            case .fill: continue
            }
            let descriptor = MTL4RenderPipelineDescriptor()
            descriptor.vertexFunctionDescriptor = function(
                program == .styled ? "styledVertex" : "quadVertex")
            descriptor.fragmentFunctionDescriptor = function(name + "Fragment")
            let color = descriptor.colorAttachments[0]!
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            for format in [MTLPixelFormat.bgra8Unorm, .rgba16Float] {
                color.pixelFormat = format
                for replaces in [true, false] where replaces || program != .convert {
                    color.blendingState = replaces ? .disabled : .enabled
                    let key = Key(format: format, program: program, replaces: replaces)
                    states[key] = try compiler.makeRenderPipelineState(
                        descriptor: descriptor, compilerTaskOptions: nil)
                }
            }
        }
    }

    func state(
        _ program: FrameDraws.Program, replacing: Bool, into format: MTLPixelFormat
    ) throws -> any MTLRenderPipelineState {
        let key = Key(
            format: format, program: program == .fill ? .quad : program, replaces: replacing)
        guard let state = states[key] else { throw CompositionError.unsupportedFormat }
        return state
    }
}
