// EngineGPU descriptors to Metal enums.

#if canImport(Metal)
internal import EngineGPU
internal import Metal

extension TextureFormat {
    var metal: MTLPixelFormat {
        switch self {
        case .r8Unorm: .r8Unorm
        case .r8Uint: .r8Uint
        case .rgba8Unorm: .rgba8Unorm
        case .rgba8UnormSrgb: .rgba8Unorm_srgb
        case .bgra8Unorm: .bgra8Unorm
        case .bgra8UnormSrgb: .bgra8Unorm_srgb
        case .r16Float: .r16Float
        case .rg16Float: .rg16Float
        case .rg16Unorm: .rg16Unorm
        case .rgba16Float: .rgba16Float
        case .rgba16Uint: .rgba16Uint
        case .r32Float: .r32Float
        case .rg32Float: .rg32Float
        case .rgba32Float: .rgba32Float
        case .r32Uint: .r32Uint
        case .rg32Uint: .rg32Uint
        case .depth32Float: .depth32Float
        case .depth32FloatStencil8: .depth32Float_stencil8
        case .bc4RUnorm: .bc4_rUnorm
        case .bc5RgUnorm: .bc5_rgUnorm
        case .bc7RgbaUnorm: .bc7_rgbaUnorm
        case .bc7RgbaUnormSrgb: .bc7_rgbaUnorm_srgb
        }
    }
}

extension Stages {
    var metal: MTLStages {
        var out: MTLStages = []
        if contains(.compute) { out.insert(.dispatch) }
        if contains(.vertex) { out.insert(.vertex) }
        if contains(.fragment) { out.insert(.fragment) }
        if contains(.transfer) { out.insert(.blit) }
        return out
    }
}

extension CompareOp {
    var metal: MTLCompareFunction {
        switch self {
        case .never: .never
        case .less: .less
        case .equal: .equal
        case .lessEqual: .lessEqual
        case .greater: .greater
        case .notEqual: .notEqual
        case .greaterEqual: .greaterEqual
        case .always: .always
        }
    }
}

extension StencilOperation {
    var metal: MTLStencilOperation {
        switch self {
        case .keep: .keep
        case .zero: .zero
        case .replace: .replace
        case .incrementClamp: .incrementClamp
        case .decrementClamp: .decrementClamp
        case .invert: .invert
        case .incrementWrap: .incrementWrap
        case .decrementWrap: .decrementWrap
        }
    }
}

extension BlendFactor {
    var metal: MTLBlendFactor {
        switch self {
        case .zero: .zero
        case .one: .one
        case .sourceColor: .sourceColor
        case .oneMinusSourceColor: .oneMinusSourceColor
        case .sourceAlpha: .sourceAlpha
        case .oneMinusSourceAlpha: .oneMinusSourceAlpha
        case .destinationColor: .destinationColor
        case .oneMinusDestinationColor: .oneMinusDestinationColor
        case .destinationAlpha: .destinationAlpha
        case .oneMinusDestinationAlpha: .oneMinusDestinationAlpha
        }
    }
}

extension BlendOperation {
    var metal: MTLBlendOperation {
        switch self {
        case .add: .add
        case .subtract: .subtract
        case .reverseSubtract: .reverseSubtract
        case .min: .min
        case .max: .max
        }
    }
}

extension ColorWriteMask {
    var metal: MTLColorWriteMask {
        var out: MTLColorWriteMask = []
        if contains(.red) { out.insert(.red) }
        if contains(.green) { out.insert(.green) }
        if contains(.blue) { out.insert(.blue) }
        if contains(.alpha) { out.insert(.alpha) }
        return out
    }
}

extension PrimitiveType {
    var metal: MTLPrimitiveType {
        switch self {
        case .point: .point
        case .line: .line
        case .lineStrip: .lineStrip
        case .triangle: .triangle
        case .triangleStrip: .triangleStrip
        }
    }
}

extension IndexType {
    var metal: MTLIndexType { self == .uint16 ? .uint16 : .uint32 }
}

extension Winding {
    var metal: MTLWinding { self == .clockwise ? .clockwise : .counterClockwise }
}

extension MTLSize {
    init(_ v: SIMD3<UInt32>) {
        self.init(width: Int(v.x), height: Int(v.y), depth: Int(v.z))
    }
}

/// Every GPU stage an encoder's consumer barrier waits for.
let allGPUStages: MTLStages = [.dispatch, .blit, .vertex, .fragment, .object, .mesh]
#endif
