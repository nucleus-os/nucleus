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
    /// The functions that draw a batch.
    enum Shader: String, CaseIterable {
        case quad, copy, shrunk, shape, styled, convert

        /// `copy` draws a batch of quads that all show an image's pixels as
        /// they are, whole pixels away. That covers most of a window, and the
        /// other features cost even the pixels that ask for none.
        init(_ batch: FrameDraws.Batch, of draws: FrameDraws) {
            switch batch.program {
            case .fill: self = .quad
            case .quad:
                let quads = draws.quads[batch.first..<(batch.first + batch.count)]
                self = quads.allSatisfy(Self.isCopy) ? .copy : .quad
            case .shrunk: self = .shrunk
            case .shape: self = .shape
            case .styled: self = .styled
            case .convert: self = .convert
            }
        }

        private static func isCopy(_ quad: FrameDraws.Quad) -> Bool {
            guard quad.features == [.image, .exact], quad.color == SIMD4(repeating: 1),
                quad.column.lowHalf == SIMD2(1, 0), quad.row.lowHalf == SIMD2(0, 1)
            else { return false }
            // The quad's own shader stays within these texels.
            let (x, y) = (quad.column.z, quad.row.z)
            let texels = quad.area + SIMD4(x, y, x, y) + SIMD4(0.5, 0.5, -0.5, -0.5)
            return texels.x >= quad.texels.x && texels.y >= quad.texels.y
                && texels.z <= quad.texels.z && texels.w <= quad.texels.w
        }
    }

    private struct Key: Hashable {
        let format: MTLPixelFormat
        let shader: Shader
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
        for shader in Shader.allCases {
            let descriptor = MTL4RenderPipelineDescriptor()
            let input = shader == .copy || shader == .styled ? shader : .quad
            descriptor.vertexFunctionDescriptor = function(input.rawValue + "Vertex")
            descriptor.fragmentFunctionDescriptor = function(shader.rawValue + "Fragment")
            let color = descriptor.colorAttachments[0]!
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            for format in [MTLPixelFormat.bgra8Unorm, .rgba16Float] {
                color.pixelFormat = format
                for replaces in [true, false] where replaces || shader != .convert {
                    color.blendingState = replaces ? .disabled : .enabled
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
}
