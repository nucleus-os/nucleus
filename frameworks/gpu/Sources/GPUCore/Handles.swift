// Resource handles: what encoders and argument tables take. Each resource has one owner
// (`GPUResource`, Resources.swift); its handle is a plain `BitwiseCopyable` index and generation
// into the device's registry, so binding a resource touches no reference count. The device
// checks the generation on every bind, catching a handle whose owner is gone.

/// The kinds of resource a device registers.
public enum ResourceKind: UInt8, BitwiseCopyable, Sendable {
    case buffer, texture, textureTable, sampler, computePipeline, renderPipeline, upscaler,
        interpolator
}

/// A resource kind at the type level: tags handles and owners, and names what an owner records
/// about its resource.
public protocol GPUResourceKind: Sendable {
    /// What the owner keeps about the resource (sizes, formats), readable without the device.
    associatedtype Info: Sendable, BitwiseCopyable
    static var kind: ResourceKind { get }
}

@frozen public struct GPUHandle<Kind: GPUResourceKind>: BitwiseCopyable, Hashable, Sendable {
    public let index: UInt32
    /// Allocation identity checked before using or retiring a registry slot.
    public let generation: UInt64

    /// Identifies one allocation in its owning device registry.
    @inlinable public init(index: UInt32, generation: UInt64) {
        self.index = index
        self.generation = generation
    }

    /// No resource: the placeholder in unused argument-table slots.
    @inlinable public static var none: Self { Self(index: .max, generation: 0) }
    @inlinable public var isNone: Bool { index == .max }
}

public enum BufferResource: GPUResourceKind {
    @frozen public struct Info: Sendable, BitwiseCopyable {
        public let size: Int
        public let usage: MemoryUsage
        @inlinable public init(size: Int, usage: MemoryUsage) {
            self.size = size
            self.usage = usage
        }
    }
    public static var kind: ResourceKind { .buffer }
}

public enum TextureResource: GPUResourceKind {
    public typealias Info = TextureInfo
    public static var kind: ResourceKind { .texture }
}

public enum TextureTableResource: GPUResourceKind {
    @frozen public struct Info: Sendable, BitwiseCopyable {
        public let capacity: Int
        @inlinable public init(capacity: Int) { self.capacity = capacity }
    }
    public static var kind: ResourceKind { .textureTable }
}

public enum SamplerResource: GPUResourceKind {
    public typealias Info = SamplerDescriptor
    public static var kind: ResourceKind { .sampler }
}

public enum ComputePipelineResource: GPUResourceKind {
    @frozen public struct Info: Sendable, BitwiseCopyable {
        /// The most threads one threadgroup of this kernel may hold (register use lowers it
        /// below the device's 1024).
        public let maxThreadsPerThreadgroup: Int
        @inlinable public init(maxThreadsPerThreadgroup: Int) {
            self.maxThreadsPerThreadgroup = maxThreadsPerThreadgroup
        }
    }
    public static var kind: ResourceKind { .computePipeline }
}

public enum RenderPipelineResource: GPUResourceKind {
    @frozen public struct Info: Sendable, BitwiseCopyable {
        public let isMeshPipeline: Bool
        @inlinable public init(isMeshPipeline: Bool) { self.isMeshPipeline = isMeshPipeline }
    }
    public static var kind: ResourceKind { .renderPipeline }
}

public enum UpscalerResource: GPUResourceKind {
    @frozen public struct Info: Sendable, BitwiseCopyable {
        public let denoises: Bool
        @inlinable public init(denoises: Bool) { self.denoises = denoises }
    }
    public static var kind: ResourceKind { .upscaler }
}

public enum InterpolatorResource: GPUResourceKind {
    @frozen public struct Info: Sendable, BitwiseCopyable { @inlinable public init() {} }
    public static var kind: ResourceKind { .interpolator }
}

public typealias BufferHandle = GPUHandle<BufferResource>
public typealias TextureHandle = GPUHandle<TextureResource>
public typealias TextureTableHandle = GPUHandle<TextureTableResource>
public typealias SamplerHandle = GPUHandle<SamplerResource>
public typealias ComputePipelineHandle = GPUHandle<ComputePipelineResource>
public typealias RenderPipelineHandle = GPUHandle<RenderPipelineResource>
public typealias UpscalerHandle = GPUHandle<UpscalerResource>
public typealias InterpolatorHandle = GPUHandle<InterpolatorResource>
