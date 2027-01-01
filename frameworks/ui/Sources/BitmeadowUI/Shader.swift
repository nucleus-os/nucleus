internal import BitmeadowGeometry
public import BitmeadowGraphics

/// A procedural SkSL color shader with ordered, dynamically bound uniforms.
/// The program receives local points and returns a premultiplied color.
public struct Shader: Sendable, Equatable {
    /// Uniform values in declaration order. Bind only floating-point uniforms.
    public enum Argument: Sendable, Equatable {
        /// One scalar.
        case float(Float)
        /// A two-component vector.
        case float2(Float, Float)
        /// A three-component vector.
        case float3(Float, Float, Float)
        /// A four-component vector.
        case float4(Float, Float, Float, Float)
        /// Unpremultiplied extended sRGB and alpha.
        case color(Color)
        /// The shading bounds as x, y, width and height in local points.
        case boundingRect
    }

    let source: String
    let arguments: [Argument]

    /// Bind a program. The renderer shares compiled code across argument changes.
    public init(sksl: String, arguments: [Argument] = []) {
        source = sksl
        self.arguments = arguments
    }

    func uniforms(in bounds: Rect) -> [Float]? {
        guard !source.isEmpty else { return nil }
        var result: [Float] = []
        for argument in arguments {
            switch argument {
            case .float(let x): result.append(x)
            case .float2(let x, let y): result += [x, y]
            case .float3(let x, let y, let z): result += [x, y, z]
            case .float4(let x, let y, let z, let w): result += [x, y, z, w]
            case .color(let color):
                result += [Float(color.r), Float(color.g), Float(color.b), Float(color.a)]
            case .boundingRect:
                result += [
                    Float(bounds.origin.x), Float(bounds.origin.y),
                    Float(bounds.size.width), Float(bounds.size.height),
                ]
            }
        }
        return result.allSatisfy(\.isFinite) ? result : nil
    }
}
