// Texture formats and their memory layout.

public enum TextureFormat: UInt8, BitwiseCopyable, Sendable, CaseIterable {
    case r8Unorm, r8Uint, rgba8Unorm, rgba8UnormSrgb, bgra8Unorm, bgra8UnormSrgb
    case r16Float, rg16Float, rg16Unorm, rgba16Float, rgba16Uint
    case r32Float, rg32Float, rgba32Float, r32Uint, rg32Uint
    case depth32Float
    /// Depth with an 8-bit stencil plane (the mirror's aperture mask). Renderable and sampled as
    /// depth; never CPU-written.
    case depth32FloatStencil8
    /// Block-compressed, 4×4 texel blocks: BC4 (one channel, 8 bytes a block), BC5 (two, 16),
    /// BC7 (RGBA, 16). Apple-silicon Macs and desktop Vulkan support all three.
    case bc4RUnorm, bc5RgUnorm, bc7RgbaUnorm, bc7RgbaUnormSrgb

    /// Bytes per block for block-compressed formats (blocks are 4×4 texels), or nil.
    @inlinable public var blockBytes: Int? {
        switch self {
        case .bc4RUnorm: 8
        case .bc5RgUnorm, .bc7RgbaUnorm, .bc7RgbaUnormSrgb: 16
        default: nil
        }
    }

    /// Bytes per texel of an uncompressed format (0 for block-compressed ones).
    @inlinable public var bytesPerPixel: Int {
        switch self {
        case .r8Unorm, .r8Uint: 1
        case .r16Float: 2
        case .rgba8Unorm, .rgba8UnormSrgb, .bgra8Unorm, .bgra8UnormSrgb, .rg16Float, .rg16Unorm,
            .r32Float, .r32Uint, .depth32Float:
            4
        case .rgba16Float, .rgba16Uint, .rg32Float, .rg32Uint, .depth32FloatStencil8: 8
        case .rgba32Float: 16
        case .bc4RUnorm, .bc5RgUnorm, .bc7RgbaUnorm, .bc7RgbaUnormSrgb: 0
        }
    }

    /// Depth formats: attached as a pass's depth target.
    @inlinable public var isDepth: Bool { self == .depth32Float || self == .depth32FloatStencil8 }
    @inlinable public var hasStencil: Bool { self == .depth32FloatStencil8 }

    /// Bytes per row of a level `width` texels wide (a row of blocks when compressed).
    @inlinable public func rowBytes(width: Int) -> Int {
        if let block = blockBytes { (width + 3) / 4 * block } else { width * bytesPerPixel }
    }

    /// Bytes of a whole `width` × `height` level.
    @inlinable public func levelBytes(width: Int, height: Int) -> Int {
        rowBytes(width: width) * (blockBytes == nil ? height : (height + 3) / 4)
    }
}

public enum TextureDimension: UInt8, BitwiseCopyable, Sendable {
    case d2, d3
    /// One cube map of `width` × `width` texels a face. Slice = face, in +X, −X, +Y, −Y, +Z, −Z
    /// order.
    case cube
    /// `depth` cube maps of `width` × `width` texels. Slice = cube × 6 + face, faces in +X, −X,
    /// +Y, −Y, +Z, −Z order.
    case cubeArray
}

@frozen public struct TextureUsage: OptionSet, BitwiseCopyable, Sendable {
    public let rawValue: UInt8
    @inlinable public init(rawValue: UInt8) { self.rawValue = rawValue }
    @inlinable public static var sampled: Self { Self(rawValue: 1) }
    /// Read and written by shaders (implies sampled).
    @inlinable public static var storage: Self { Self(rawValue: 2) }
    @inlinable public static var renderTarget: Self { Self(rawValue: 4) }
}

/// What a texture owner records about its texture.
@frozen public struct TextureInfo: BitwiseCopyable, Sendable {
    public let dimension: TextureDimension
    public let format: TextureFormat
    public let width: Int
    public let height: Int
    /// Depth of a 3D texture, cube count of a cube array, 1 otherwise.
    public let depth: Int
    public let mipLevels: Int
    /// Samples per texel: above 1 for a multisampled render target (2D, one mip).
    public let sampleCount: Int

    @inlinable public init(
        dimension: TextureDimension, format: TextureFormat, width: Int, height: Int, depth: Int,
        mipLevels: Int,
        sampleCount: Int = 1
    ) {
        self.dimension = dimension
        self.format = format
        self.width = width
        self.height = height
        self.depth = depth
        self.mipLevels = mipLevels
        self.sampleCount = sampleCount
    }

    /// Slices a level holds: 6 a cube, the layers of a cube array, 1 otherwise (a 3D texture's
    /// depth layers belong to one slice).
    @inlinable public var sliceCount: Int {
        switch dimension {
        case .d2, .d3: 1
        case .cube: 6
        case .cubeArray: depth * 6
        }
    }

    /// Width and height of mip level `mip`.
    @inlinable public func size(mip: Int) -> (width: Int, height: Int) {
        (max(width >> mip, 1), max(height >> mip, 1))
    }
}
