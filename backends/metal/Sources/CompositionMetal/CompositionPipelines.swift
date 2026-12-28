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
        case shrunk, shape, styled, convert

        /// Call `draw` with the records of `batch`, in order, and the shader to
        /// draw them with. A few quads cover most of a window. Each of those is
        /// drawn alone, where its pixels cost least, and small ones together.
        static func divide(
            _ batch: FrameDraws.Batch, of draws: FrameDraws,
            _ draw: (Shader, Range<Int>) throws -> Void
        ) rethrows {
            let all = batch.first..<(batch.first + batch.count)
            switch batch.program {
            case .shrunk: return try draw(.shrunk, all)
            case .shape: return try draw(.shape, all)
            case .styled: return try draw(.styled, all)
            case .convert: return try draw(.convert, all)
            case .fill, .quad: break
            }
            var first = all.lowerBound
            var areCopies = true
            for index in all {
                let quad = draws.quads[index]
                let isCopy = isCopy(quad)
                let size = quad.area.highHalf - quad.area.lowHalf
                guard size.x * size.y >= 65_536 else {
                    areCopies = areCopies && isCopy
                    continue
                }
                if first < index { try draw(areCopies ? .copy : .quad, first..<index) }
                try draw(isCopy ? .copy : .lone, index..<(index + 1))
                first = index + 1
                areCopies = true
            }
            if first < all.upperBound {
                try draw(areCopies ? .copy : .quad, first..<all.upperBound)
            }
        }

        private static func isCopy(_ quad: FrameDraws.Quad) -> Bool {
            guard quad.features == [.image, .exact], quad.color == SIMD4(repeating: 1),
                quad.column.lowHalf == SIMD2(1, 0), quad.row.lowHalf == SIMD2(0, 1)
            else { return false }
            // The other shaders stay within these texels.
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
            let color = descriptor.colorAttachments[0]!
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            for format in [MTLPixelFormat.bgra8Unorm, .rgba16Float] {
                color.pixelFormat = format
                for replaces in [true, false] where replaces || shader != .convert {
                    color.blendingState = replaces ? .disabled : .enabled
                    let hasOwn = replaces && (shader == .quad || shader == .lone)
                    descriptor.fragmentFunctionDescriptor = function(
                        shader.rawValue + (hasOwn ? "ReplacingFragment" : "Fragment"))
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
