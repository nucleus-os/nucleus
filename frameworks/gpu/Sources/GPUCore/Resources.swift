// Single owners of GPU resources, and their deferred release.
//
// A resource has exactly one owner, a `~Copyable` `GPUResource`. Dropping the owner retires the
// resource: it goes on the device's retirement queue stamped with the frame being recorded, and
// the device releases it once its timeline shows that frame complete. A resource dropped while
// the GPU may still read it therefore stays valid until then; there is no destroy call to
// forget or to repeat.

internal import BitmeadowSynchronization

/// One retired resource and the frame after whose completion it may be released.
@frozen public struct RetiredResource: BitwiseCopyable, Sendable {
    public let kind: ResourceKind
    public let index: UInt32
    /// Allocation identity checked before using or retiring a registry slot.
    public let generation: UInt64
    public let frame: UInt64
}

/// The queue between owners (which retire on `deinit`) and the device (which releases). The one
/// shared object of the GPU layer: owners may be dropped on any thread.
public final class Retirement: Sendable {
    private struct State: ~Copyable {
        /// The frame being recorded, or the last one submitted between frames:
        /// any frame that can still use a resource dropped now.
        var frame: UInt64 = 0
        var pending = UniqueArray<RetiredResource>()
    }
    private let state = Lock(State())

    public init() {}

    /// Called by owners.
    @usableFromInline func retire(_ kind: ResourceKind, index: UInt32, generation: UInt64) {
        state.withLock {
            $0.pending.append(
                RetiredResource(
                    kind: kind, index: index, generation: generation, frame: $0.frame))
        }
    }

    /// The device announces each frame before recording it.
    public func beginFrame(_ frame: UInt64) {
        state.withLock { $0.frame = frame }
    }

    /// Hands every resource whose frame is at most `completed` to `release` and forgets it.
    public func drain(completed: UInt64, _ release: (RetiredResource) -> Void) {
        state.withLock { state in
            var i = 0
            while i < state.pending.count {
                if state.pending[i].frame <= completed {
                    release(state.pending[i])
                    state.pending.swapAt(i, state.pending.count - 1)
                    state.pending.removeLast()
                } else {
                    i += 1
                }
            }
        }
    }

    /// Resources retired but not yet released.
    public var pendingCount: Int { state.withLock { $0.pending.count } }
}

/// The single owner of one GPU resource.
public struct GPUResource<Kind: GPUResourceKind>: ~Copyable, Sendable {
    public let handle: GPUHandle<Kind>
    public let info: Kind.Info
    @usableFromInline let retirement: Retirement

    /// Backends create owners when they register a resource.
    public init(handle: GPUHandle<Kind>, info: Kind.Info, retirement: Retirement) {
        self.handle = handle
        self.info = info
        self.retirement = retirement
    }

    deinit {
        retirement.retire(Kind.kind, index: handle.index, generation: handle.generation)
    }
}

public typealias GPUBuffer = GPUResource<BufferResource>
public typealias GPUTexture = GPUResource<TextureResource>
public typealias GPUTextureTable = GPUResource<TextureTableResource>
public typealias GPUSampler = GPUResource<SamplerResource>
public typealias ComputePipeline = GPUResource<ComputePipelineResource>
public typealias RenderPipeline = GPUResource<RenderPipelineResource>
public typealias Upscaler = GPUResource<UpscalerResource>
public typealias Interpolator = GPUResource<InterpolatorResource>
