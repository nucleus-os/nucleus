// The resources bound to one dispatch, or to one stage group of a draw: fixed slots, no
// allocation. A value type, built per dispatch and handed to the encoder, which writes its
// occupied slots into the backend's argument table (Metal snapshots the table at each dispatch
// and draw). Inline constants do not live here: the encoder copies them straight into the
// frame's upload ring (`setConstants`).

@frozen public enum BufferBinding: BitwiseCopyable, Sendable {
    case buffer(BufferHandle, offset: Int)
    /// A bindless texture table, bound as the buffer of its entries.
    case textureTable(TextureTableHandle)
}

@frozen public struct ArgumentTable: BitwiseCopyable, Sendable {
    /// Slot counts: the shaders bind buffers up to [[buffer(17)]] and textures up to
    /// [[texture(18)]]; Metal 4 tables allow 31 and 32.
    public static let bufferSlots = 24
    public static let textureSlots = 24
    public static let samplerSlots = 4

    public var buffers: [24 of BufferBinding]
    public var textures: [24 of TextureHandle]
    public var samplers: [4 of SamplerHandle]
    /// Occupied slots, bit i for slot i.
    public var bufferMask: UInt32 = 0
    public var textureMask: UInt32 = 0
    public var samplerMask: UInt8 = 0

    @inlinable public init() {
        buffers = .init(repeating: .buffer(.none, offset: 0))
        textures = .init(repeating: .none)
        samplers = .init(repeating: .none)
    }

    @inlinable public mutating func setBuffer(_ buffer: BufferHandle, offset: Int = 0, at slot: Int)
    {
        buffers[slot] = .buffer(buffer, offset: offset)
        bufferMask |= 1 << UInt32(slot)
    }

    @inlinable public mutating func setTextureTable(_ table: TextureTableHandle, at slot: Int) {
        buffers[slot] = .textureTable(table)
        bufferMask |= 1 << UInt32(slot)
    }

    @inlinable public mutating func setTexture(_ texture: TextureHandle, at slot: Int) {
        textures[slot] = texture
        textureMask |= 1 << UInt32(slot)
    }

    @inlinable public mutating func setSampler(_ sampler: SamplerHandle, at slot: Int) {
        samplers[slot] = sampler
        samplerMask |= 1 << UInt8(slot)
    }

    // Chaining forms, for building a table in one expression.

    @inlinable public func buffer(_ buffer: BufferHandle, offset: Int = 0, at slot: Int) -> Self {
        var t = self
        t.setBuffer(buffer, offset: offset, at: slot)
        return t
    }

    @inlinable public func textureTable(_ table: TextureTableHandle, at slot: Int) -> Self {
        var t = self
        t.setTextureTable(table, at: slot)
        return t
    }

    @inlinable public func texture(_ texture: TextureHandle, at slot: Int) -> Self {
        var t = self
        t.setTexture(texture, at: slot)
        return t
    }

    @inlinable public func sampler(_ sampler: SamplerHandle, at slot: Int) -> Self {
        var t = self
        t.setSampler(sampler, at: slot)
        return t
    }
}
