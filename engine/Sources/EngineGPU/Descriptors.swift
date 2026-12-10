// What resources, pipelines and passes are created from.

public import EngineMath

/// Where a buffer lives and who touches it. On unified memory (Apple silicon) every kind is
/// CPU-visible and zero-copy; on a discrete GPU, `gpuOnly` is device-local (uploaded through
/// staging), `upload` host-visible and `readback` host-cached.
public enum MemoryUsage: UInt8, BitwiseCopyable, Sendable {
    /// Written by the GPU (or once at creation), never read by the CPU.
    case gpuOnly
    /// Written by the CPU (per frame or at load), read by the GPU.
    case upload
    /// Written by the GPU, read by the CPU once the writing frame has completed.
    case readback
}

public struct BufferDescriptor: Sendable {
    public var label: String
    public var size: Int
    public var usage: MemoryUsage

    public init(_ label: String, size: Int, usage: MemoryUsage = .upload) {
        self.label = label
        self.size = size
        self.usage = usage
    }
}

public struct TextureDescriptor: Sendable {
    public var label: String
    public var dimension: TextureDimension
    public var width: Int
    public var height: Int
    /// Depth of a 3D texture, cube count of a cube array, 1 for 2D.
    public var depth: Int
    public var format: TextureFormat
    public var usage: TextureUsage
    /// The CPU writes the texture (shared memory). Otherwise it is GPU-private.
    public var cpuAccess: Bool
    public var mipLevels: Int
    /// Samples per texel. Above 1 makes a multisampled render target: 2D, one mip level, resolved
    /// into a single-sample texture by the pass that renders it.
    public var sampleCount: Int

    public init(
        _ label: String, dimension: TextureDimension = .d2, width: Int, height: Int, depth: Int = 1,
        format: TextureFormat, usage: TextureUsage, cpuAccess: Bool = false, mipLevels: Int = 1,
        sampleCount: Int = 1
    ) {
        self.label = label
        self.dimension = dimension
        self.width = width
        self.height = height
        self.depth = depth
        self.format = format
        self.usage = usage
        self.cpuAccess = cpuAccess
        self.mipLevels = mipLevels
        self.sampleCount = sampleCount
    }

    /// A cube map of `size`² texels a face.
    public static func cube(
        _ label: String, size: Int, mipLevels: Int = 1, format: TextureFormat, usage: TextureUsage
    ) -> Self {
        Self(
            label, dimension: .cube, width: size, height: size, format: format, usage: usage,
            mipLevels: mipLevels)
    }

    /// `cubes` cube maps of `size`² texels a face, CPU-writable.
    public static func cubeArray(
        _ label: String, size: Int, cubes: Int, mipLevels: Int, format: TextureFormat,
        usage: TextureUsage
    ) -> Self {
        Self(
            label, dimension: .cubeArray, width: size, height: size, depth: cubes, format: format,
            usage: usage, cpuAccess: true, mipLevels: mipLevels)
    }

    /// The level count of a full mip chain down to 1×1.
    public static func fullMipCount(width: Int, height: Int) -> Int {
        Int.bitWidth - max(width, height, 1).leadingZeroBitCount
    }

    var info: TextureInfo {
        TextureInfo(
            dimension: dimension, format: format, width: width, height: height, depth: depth,
            mipLevels: max(mipLevels, 1), sampleCount: max(sampleCount, 1))
    }
}

public enum Filter: UInt8, BitwiseCopyable, Sendable { case nearest, linear }
public enum AddressMode: UInt8, BitwiseCopyable, Sendable { case clampToEdge, `repeat` }

public struct SamplerDescriptor: BitwiseCopyable, Sendable {
    public var filter: Filter
    public var address: AddressMode
    public init(filter: Filter, address: AddressMode) {
        self.filter = filter
        self.address = address
    }
}

public enum BlendFactor: UInt8, BitwiseCopyable, Sendable {
    case zero, one
    case sourceColor, oneMinusSourceColor, sourceAlpha, oneMinusSourceAlpha
    case destinationColor, oneMinusDestinationColor, destinationAlpha, oneMinusDestinationAlpha
}

public enum BlendOperation: UInt8, BitwiseCopyable, Sendable {
    case add, subtract, reverseSubtract, min, max
}

/// `source × src + destination × dst`, combined by `operation`.
@frozen public struct BlendEquation: BitwiseCopyable, Sendable, Equatable {
    public var source: BlendFactor
    public var destination: BlendFactor
    public var operation: BlendOperation
    @inlinable public init(
        _ source: BlendFactor, _ destination: BlendFactor, _ operation: BlendOperation = .add
    ) {
        self.source = source
        self.destination = destination
        self.operation = operation
    }
}

@frozen public struct ColorWriteMask: OptionSet, BitwiseCopyable, Sendable {
    public let rawValue: UInt8
    @inlinable public init(rawValue: UInt8) { self.rawValue = rawValue }
    @inlinable public static var red: Self { Self(rawValue: 1) }
    @inlinable public static var green: Self { Self(rawValue: 2) }
    @inlinable public static var blue: Self { Self(rawValue: 4) }
    @inlinable public static var alpha: Self { Self(rawValue: 8) }
    @inlinable public static var all: Self { Self(rawValue: 15) }
}

/// How a pipeline's fragments combine with its colour targets: separate colour and alpha
/// equations (nil: written as is), and which channels are written at all.
@frozen public struct BlendState: BitwiseCopyable, Sendable {
    public var color: BlendEquation?
    public var alpha: BlendEquation?
    public var writeMask: ColorWriteMask

    @inlinable
    public init(color: BlendEquation?, alpha: BlendEquation?, writeMask: ColorWriteMask = .all) {
        self.color = color
        self.alpha = alpha
        self.writeMask = writeMask
    }

    @inlinable public static var opaque: Self { Self(color: nil, alpha: nil) }
    /// `src + dst × (1 − src.a)`: premultiplied alpha, additive where src.a = 0.
    @inlinable public static var premultiplied: Self {
        Self(
            color: BlendEquation(.one, .oneMinusSourceAlpha),
            alpha: BlendEquation(.one, .oneMinusSourceAlpha))
    }
    @inlinable public static var additive: Self {
        Self(color: BlendEquation(.one, .one), alpha: BlendEquation(.one, .one))
    }
    /// Straight-alpha "over": colour `src × src.a + dst × (1 − src.a)`, alpha
    /// `src.a + dst.a × (1 − src.a)` (the reference's `renderBlendOver`).
    @inlinable public static var over: Self {
        Self(
            color: BlendEquation(.sourceAlpha, .oneMinusSourceAlpha),
            alpha: BlendEquation(.one, .oneMinusSourceAlpha))
    }

    /// The same blending with only `mask`'s channels written; `[]` writes no colour at all
    /// (a depth- or stencil-only draw).
    @inlinable public func writing(_ mask: ColorWriteMask) -> Self {
        var copy = self
        copy.writeMask = mask
        return copy
    }
}

public enum CompareOp: UInt8, BitwiseCopyable, Sendable {
    case never, less, equal, lessEqual, greater, notEqual, greaterEqual, always
}

public enum StencilOperation: UInt8, BitwiseCopyable, Sendable {
    case keep, zero, replace, incrementClamp, decrementClamp, invert, incrementWrap, decrementWrap
}

/// The stencil test, for both faces: passes when `reference & readMask` compares true against
/// `stored & readMask`; the chosen operation's result is written through `writeMask`.
@frozen public struct StencilState: BitwiseCopyable, Sendable {
    public var compare: CompareOp
    /// When the stencil test fails.
    public var fail: StencilOperation
    /// When the stencil test passes and the depth test fails.
    public var depthFail: StencilOperation
    /// When both pass.
    public var pass: StencilOperation
    public var readMask: UInt8
    public var writeMask: UInt8
    /// Set with the pipeline at each draw.
    public var reference: UInt8

    @inlinable
    public init(
        compare: CompareOp, fail: StencilOperation = .keep, depthFail: StencilOperation = .keep,
        pass: StencilOperation = .keep, readMask: UInt8 = 0xFF, writeMask: UInt8 = 0xFF,
        reference: UInt8
    ) {
        self.compare = compare
        self.fail = fail
        self.depthFail = depthFail
        self.pass = pass
        self.readMask = readMask
        self.writeMask = writeMask
        self.reference = reference
    }
}

@frozen public struct DepthStencilState: BitwiseCopyable, Sendable {
    public var compare: CompareOp
    public var write: Bool
    /// The stencil test, for passes whose depth target has stencil.
    public var stencil: StencilState?
    @inlinable public init(compare: CompareOp, write: Bool, stencil: StencilState? = nil) {
        self.compare = compare
        self.write = write
        self.stencil = stencil
    }
}

public enum PrimitiveType: UInt8, BitwiseCopyable, Sendable {
    case point, line, lineStrip, triangle, triangleStrip
}

public enum IndexType: UInt8, BitwiseCopyable, Sendable {
    case uint16, uint32
    @inlinable public var size: Int { self == .uint16 ? 2 : 4 }
}

/// A rectangle of a texture level, in texels.
@frozen public struct TextureRegion: BitwiseCopyable, Sendable {
    public var x: Int, y: Int, width: Int, height: Int
    @inlinable public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Which winding faces the viewer.
public enum Winding: UInt8, BitwiseCopyable, Sendable { case clockwise, counterClockwise }

/// The object (task) and mesh stages of a mesh pipeline, which replace the vertex stage.
public struct MeshStages: Sendable {
    public var objectEntry: String?
    public var meshEntry: String
    public init(objectEntry: String? = nil, meshEntry: String) {
        self.objectEntry = objectEntry
        self.meshEntry = meshEntry
    }
}

public struct RenderPipelineDescriptor: Sendable {
    public var label: String
    /// Ignored by mesh pipelines.
    public var vertexEntry: String
    public var fragmentEntry: String
    public var colorFormats: [TextureFormat]
    public var blend: BlendState
    /// Depth and stencil tests, for passes with a depth attachment.
    public var depthStencil: DepthStencilState?
    /// Cull back faces (front faces are counter-clockwise unless the pass sets otherwise:
    /// `RenderEncoder.setFrontFace`).
    public var cullBack: Bool
    /// Samples per pixel of the targets this pipeline draws into.
    public var sampleCount: Int
    public var mesh: MeshStages?

    public init(
        _ label: String, vertexEntry: String = "", fragmentEntry: String,
        colorFormats: [TextureFormat],
        blend: BlendState = .opaque, depthStencil: DepthStencilState? = nil, cullBack: Bool = false,
        sampleCount: Int = 1, mesh: MeshStages? = nil
    ) {
        self.label = label
        self.vertexEntry = vertexEntry
        self.fragmentEntry = fragmentEntry
        self.colorFormats = colorFormats
        self.blend = blend
        self.depthStencil = depthStencil
        self.cullBack = cullBack
        self.sampleCount = sampleCount
        self.mesh = mesh
    }
}

/// Pipeline stages, for barriers.
@frozen public struct Stages: OptionSet, BitwiseCopyable, Sendable {
    public let rawValue: UInt8
    @inlinable public init(rawValue: UInt8) { self.rawValue = rawValue }
    @inlinable public static var compute: Self { Self(rawValue: 1) }
    @inlinable public static var vertex: Self { Self(rawValue: 2) }
    @inlinable public static var fragment: Self { Self(rawValue: 4) }
    @inlinable public static var transfer: Self { Self(rawValue: 8) }
    @inlinable public static var all: Self { [.compute, .vertex, .fragment, .transfer] }
}

public enum LoadOp: BitwiseCopyable, Sendable {
    case clear(SIMD4<Float>)
    case load
    case dontCare
}

@frozen public struct ColorAttachment: BitwiseCopyable, Sendable {
    public var texture: TextureHandle
    public var load: LoadOp
    /// Keep the (multisampled) texture's contents after the pass.
    public var store: Bool
    /// A single-sample texture the multisampled `texture` resolves into (the average of each
    /// pixel's samples) as the pass ends, or `.none`.
    public var resolve: TextureHandle
    @inlinable public init(
        _ texture: TextureHandle, load: LoadOp, store: Bool = true, resolve: TextureHandle = .none
    ) {
        self.texture = texture
        self.load = load
        self.store = store
        self.resolve = resolve
    }
}

/// The depth target, and its stencil plane when the format has one.
@frozen public struct DepthAttachment: BitwiseCopyable, Sendable {
    public var texture: TextureHandle
    /// Clear value, or nil to load.
    public var clear: Float?
    /// Stencil clear value, or nil to load. Ignored without a stencil plane.
    public var stencilClear: UInt8?
    public var store: Bool
    /// A single-sample depth texture the multisampled `texture` resolves into (each pixel's
    /// sample 0; its stencil too) as the pass ends, or `.none`.
    public var resolve: TextureHandle
    @inlinable public init(
        _ texture: TextureHandle, clear: Float?, stencilClear: UInt8? = nil, store: Bool,
        resolve: TextureHandle = .none
    ) {
        self.texture = texture
        self.clear = clear
        self.stencilClear = stencilClear
        self.store = store
        self.resolve = resolve
    }
}

/// A render pass's targets: up to eight colour attachments and an optional depth attachment.
@frozen public struct RenderPassDescriptor: BitwiseCopyable, Sendable {
    public static let maxColorAttachments = 8

    public var colors: [8 of ColorAttachment]
    public var colorCount: Int
    public var depth: DepthAttachment?
    public var width: Int
    public var height: Int

    @inlinable
    public init<let count: Int>(
        width: Int, height: Int, colors: [count of ColorAttachment], depth: DepthAttachment? = nil
    ) {
        precondition(count <= Self.maxColorAttachments, "at most eight colour attachments")
        self.colors = .init(repeating: ColorAttachment(.none, load: .dontCare, store: false))
        for i in 0..<count { self.colors[i] = colors[i] }
        colorCount = count
        self.depth = depth
        self.width = width
        self.height = height
    }

    /// A depth-only pass.
    @inlinable public init(width: Int, height: Int, depth: DepthAttachment) {
        self.colors = .init(repeating: ColorAttachment(.none, load: .dontCare, store: false))
        colorCount = 0
        self.depth = depth
        self.width = width
        self.height = height
    }
}

/// A temporal upscaler, optionally denoising ray-traced input (MetalFX's temporal denoised scaler).
public struct UpscalerDescriptor: BitwiseCopyable, Sendable {
    public var denoise: Bool
    public var inputWidth: Int, inputHeight: Int
    public var outputWidth: Int, outputHeight: Int
    public var colorFormat: TextureFormat, depthFormat: TextureFormat
    public var motionFormat: TextureFormat, outputFormat: TextureFormat
    /// Guide formats, used when denoising.
    public var albedoFormat: TextureFormat, normalFormat: TextureFormat,
        roughnessFormat: TextureFormat
    /// Format of the optional specular hit-distance guide (denoising only).
    public var specularHitFormat: TextureFormat?

    public init(
        denoise: Bool, inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int,
        colorFormat: TextureFormat, depthFormat: TextureFormat, motionFormat: TextureFormat,
        outputFormat: TextureFormat, albedoFormat: TextureFormat = .rgba8Unorm,
        normalFormat: TextureFormat = .rgba16Float, roughnessFormat: TextureFormat = .r16Float,
        specularHitFormat: TextureFormat? = nil
    ) {
        self.denoise = denoise
        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.colorFormat = colorFormat
        self.depthFormat = depthFormat
        self.motionFormat = motionFormat
        self.outputFormat = outputFormat
        self.albedoFormat = albedoFormat
        self.normalFormat = normalFormat
        self.roughnessFormat = roughnessFormat
        self.specularHitFormat = specularHitFormat
    }
}

/// One frame's upscaler inputs. `depth` is device depth (reversed-Z when `depthReversed`);
/// `motion` holds previous − current position in UV units, scaled to pixels by `motionScale`;
/// `jitter` is this frame's sample offset in input pixels; normals are world-space.
public struct UpscaleInputs: BitwiseCopyable, Sendable {
    public var color: TextureHandle, depth: TextureHandle, motion: TextureHandle,
        output: TextureHandle
    public var diffuseAlbedo: TextureHandle = .none, specularAlbedo: TextureHandle = .none
    public var normal: TextureHandle = .none, roughness: TextureHandle = .none
    public var specularHitDistance: TextureHandle = .none
    public var jitter: SIMD2<Float>
    public var motionScale: SIMD2<Float>
    public var reset: Bool
    public var depthReversed: Bool
    public var worldToView: Matrix4x4<Float>
    public var viewToClip: Matrix4x4<Float>

    public init(
        color: TextureHandle, depth: TextureHandle, motion: TextureHandle, output: TextureHandle,
        jitter: SIMD2<Float>, motionScale: SIMD2<Float>, reset: Bool, depthReversed: Bool,
        worldToView: Matrix4x4<Float>, viewToClip: Matrix4x4<Float>
    ) {
        self.color = color
        self.depth = depth
        self.motion = motion
        self.output = output
        self.jitter = jitter
        self.motionScale = motionScale
        self.reset = reset
        self.depthReversed = depthReversed
        self.worldToView = worldToView
        self.viewToClip = viewToClip
    }
}

/// A frame interpolator: generates the frame halfway between two presented frames.
public struct InterpolatorDescriptor: BitwiseCopyable, Sendable {
    /// Depth and motion resolution (the render resolution).
    public var inputWidth: Int, inputHeight: Int
    /// Colour and output resolution (the presented resolution).
    public var outputWidth: Int, outputHeight: Int
    public var colorFormat: TextureFormat, outputFormat: TextureFormat
    public var depthFormat: TextureFormat, motionFormat: TextureFormat

    public init(
        inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int,
        colorFormat: TextureFormat,
        outputFormat: TextureFormat, depthFormat: TextureFormat, motionFormat: TextureFormat
    ) {
        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.colorFormat = colorFormat
        self.outputFormat = outputFormat
        self.depthFormat = depthFormat
        self.motionFormat = motionFormat
    }
}

/// One interpolation's inputs: `color` and `previousColor` are the two real frames (final,
/// display-referred); depth, motion, jitter and the matrices describe `color`.
public struct InterpolateInputs: BitwiseCopyable, Sendable {
    public var color: TextureHandle, previousColor: TextureHandle
    public var depth: TextureHandle, motion: TextureHandle, output: TextureHandle
    public var motionScale: SIMD2<Float>
    public var jitter: SIMD2<Float>
    public var deltaTime: Float
    public var near: Float, far: Float
    public var fovYDegrees: Float
    public var aspect: Float
    public var reset: Bool
    public var depthReversed: Bool
    public var worldToView: Matrix4x4<Float>
    public var viewToClip: Matrix4x4<Float>

    public init(
        color: TextureHandle, previousColor: TextureHandle, depth: TextureHandle,
        motion: TextureHandle,
        output: TextureHandle, motionScale: SIMD2<Float>, jitter: SIMD2<Float>, deltaTime: Float,
        near: Float, far: Float, fovYDegrees: Float, aspect: Float, reset: Bool,
        depthReversed: Bool,
        worldToView: Matrix4x4<Float>, viewToClip: Matrix4x4<Float>
    ) {
        self.color = color
        self.previousColor = previousColor
        self.depth = depth
        self.motion = motion
        self.output = output
        self.motionScale = motionScale
        self.jitter = jitter
        self.deltaTime = deltaTime
        self.near = near
        self.far = far
        self.fovYDegrees = fovYDegrees
        self.aspect = aspect
        self.reset = reset
        self.depthReversed = depthReversed
        self.worldToView = worldToView
        self.viewToClip = viewToClip
    }
}
