#if os(Windows)
internal import GPUCore
internal import WinSDK
internal import WinSDK.DirectX.Direct3D12
internal import WinSDK.DirectX._DXGI
internal import WindowsGraphics

/// Only the device's recording owner mutates the last-use stamp.
protocol SubmissionResource: AnyObject {
    var context: Context { get }
    var lastUse: UInt64 { get set }
}

/// The device every resource was made from. Each resource holds it, so the
/// device outlives what it made, and returns its descriptors to its pools.
@safe final class Context {
    let device: D3D12.Device
    let renderTargets: DescriptorPool
    let depthTargets: DescriptorPool
    let shaderResources: DescriptorPool

    init(_ device: consuming D3D12.Device) throws(GPUError) {
        renderTargets = try DescriptorPool(
            device, type: D3D12_DESCRIPTOR_HEAP_TYPE_RTV, capacity: 1024)
        depthTargets = try DescriptorPool(
            device, type: D3D12_DESCRIPTOR_HEAP_TYPE_DSV, capacity: 1024)
        shaderResources = try DescriptorPool(
            device, type: D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, capacity: 4096)
        self.device = device
    }
}

/// A heap of descriptors only the CPU reads, handed out one at a time.
@safe final class DescriptorPool {
    let heap: D3D12.DescriptorHeap
    let start: D3D12_CPU_DESCRIPTOR_HANDLE
    let stride: UInt64
    private var free: [Int]

    init(_ device: borrowing D3D12.Device, type: D3D12_DESCRIPTOR_HEAP_TYPE, capacity: Int)
        throws(GPUError)
    {
        do {
            heap = try device.createDescriptorHeap(
                descriptorHeapDesc: D3D12_DESCRIPTOR_HEAP_DESC(
                    Type: type, NumDescriptors: UInt32(capacity),
                    Flags: D3D12_DESCRIPTOR_HEAP_FLAG_NONE,
                    NodeMask: 0))
        } catch {
            throw .allocationFailed(label: "descriptor heap", bytes: capacity)
        }
        start = heap.getCPUDescriptorHandleForHeapStart()
        stride = UInt64(device.getDescriptorHandleIncrementSize(descriptorHeapType: type))
        free = Array((0..<capacity).reversed())
    }

    func allocate() throws(GPUError) -> Int {
        guard let index = free.popLast() else {
            throw .allocationFailed(label: "descriptor", bytes: 0)
        }
        return index
    }

    func release(_ index: Int) { free.append(index) }

    func handle(_ index: Int) -> D3D12_CPU_DESCRIPTOR_HANDLE {
        D3D12_CPU_DESCRIPTOR_HANDLE(ptr: start.ptr + UInt64(index) * stride)
    }
}

extension D3D12_RESOURCE_DESC {
    static func buffer(_ size: Int, flags: D3D12_RESOURCE_FLAGS) -> Self {
        D3D12_RESOURCE_DESC(
            Dimension: D3D12_RESOURCE_DIMENSION_BUFFER, Alignment: 0, Width: UInt64(size),
            Height: 1,
            DepthOrArraySize: 1, MipLevels: 1, Format: DXGI_FORMAT_UNKNOWN,
            SampleDesc: DXGI_SAMPLE_DESC(Count: 1, Quality: 0),
            Layout: D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
            Flags: flags)
    }
}

extension D3D12_HEAP_PROPERTIES {
    init(_ type: D3D12_HEAP_TYPE) {
        self.init(
            Type: type, CPUPageProperty: D3D12_CPU_PAGE_PROPERTY_UNKNOWN,
            MemoryPoolPreference: D3D12_MEMORY_POOL_UNKNOWN, CreationNodeMask: 0, VisibleNodeMask: 0
        )
    }

    /// Memory the CPU writes and reads through its caches and the GPU
    /// reaches across the bus, which unordered access may write: what
    /// Vulkan's host-visible coherent memory is to the other backend.
    static var shared: Self {
        D3D12_HEAP_PROPERTIES(
            Type: D3D12_HEAP_TYPE_CUSTOM, CPUPageProperty: D3D12_CPU_PAGE_PROPERTY_WRITE_BACK,
            MemoryPoolPreference: D3D12_MEMORY_POOL_L0, CreationNodeMask: 0, VisibleNodeMask: 0)
    }
}

// Mapped once. The CPU's caches stay coherent with the bus, so writes need no
// flush. Callers synchronize writes with their frames' completion and keep
// each access within the recorded length. Buffers start, and between
// submissions return, in the common state, from which the GPU promotes them
// to whatever a draw reads or writes.
@safe final class Buffer: SubmissionResource {
    let context: Context
    var lastUse: UInt64 = 0
    let resource: D3D12.Resource
    let contents: UnsafeMutableRawPointer
    let address: UInt64
    let length: Int

    init(_ context: Context, size: Int) throws(GPUError) {
        guard size > 0 else { throw .invalidResource }
        self.context = context
        do {
            resource = unsafe try context.device.createCommittedResource(
                heapProperties: .shared, heapFlags: D3D12_HEAP_FLAG_NONE,
                desc: .buffer(size, flags: D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS),
                initialResourceState: D3D12_RESOURCE_STATE_COMMON, optimizedClearValue: nil)
            var mapped: UnsafeMutableRawPointer?
            try unsafe resource.map(subresource: 0, readRange: nil, data: &mapped)
            unsafe contents = mapped!
        } catch {
            throw .allocationFailed(label: "buffer", bytes: size)
        }
        address = resource.getGPUVirtualAddress()
        length = size
    }

    deinit { unsafe resource.unmap(subresource: 0, writtenRange: nil) }
}

extension TextureFormat {
    /// The resource's format. A sampled depth target is typeless, so its
    /// depth and shader views can each read it as their own format.
    func resource(sampled: Bool) -> DXGI_FORMAT? {
        switch self {
        case .bgra8UnormSrgb: DXGI_FORMAT_B8G8R8A8_UNORM_SRGB
        case .rgba16Float: DXGI_FORMAT_R16G16B16A16_FLOAT
        case .depth32Float: sampled ? DXGI_FORMAT_R32_TYPELESS : DXGI_FORMAT_D32_FLOAT
        default: nil
        }
    }

    /// The format a render target or depth view writes.
    var target: DXGI_FORMAT {
        switch self {
        case .depth32Float: DXGI_FORMAT_D32_FLOAT
        case .rgba16Float: DXGI_FORMAT_R16G16B16A16_FLOAT
        default: DXGI_FORMAT_B8G8R8A8_UNORM_SRGB
        }
    }

    /// The format a shader reads.
    var shader: DXGI_FORMAT { self == .depth32Float ? DXGI_FORMAT_R32_FLOAT : target }
}

// A render target or depth target in GPU memory, with one view to draw to
// and, when sampled, one to read. The queue records its state between
// barriers.
@safe final class Target: SubmissionResource {
    let context: Context
    var lastUse: UInt64 = 0
    let resource: D3D12.Resource
    let format: TextureFormat
    let sampled: Bool
    let width: Int
    let height: Int
    let view: Int
    let shaderView: Int?
    /// The format the resource stores, which copies name.
    let stored: DXGI_FORMAT
    /// Whether another queue of the device also draws to it.
    let shared: Bool
    var state = D3D12_RESOURCE_STATE_COMMON

    /// A shared target holds BGRA8 without an sRGB format, as a swap
    /// chain's buffers do, and its views write and read it as sRGB.
    init(_ context: Context, _ descriptor: TextureDescriptor, shared: Bool = false)
        throws(GPUError)
    {
        guard descriptor.dimension == .d2, descriptor.sampleCount == 1, descriptor.mipLevels == 1,
            descriptor.usage.contains(.renderTarget), !descriptor.usage.contains(.storage),
            !descriptor.cpuAccess, descriptor.width > 0, descriptor.height > 0,
            let resourceFormat = descriptor.format.resource(
                sampled: descriptor.usage.contains(.sampled))
        else { throw .invalidResource }
        guard !shared || descriptor.format == .bgra8UnormSrgb else { throw .invalidResource }
        self.context = context
        self.shared = shared
        format = descriptor.format
        stored = shared ? DXGI_FORMAT_B8G8R8A8_UNORM : resourceFormat
        sampled = descriptor.usage.contains(.sampled)
        width = descriptor.width
        height = descriptor.height
        let depth = format.isDepth
        var flags =
            depth
            ? D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL : D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET
        if depth && !sampled {
            flags = D3D12_RESOURCE_FLAGS(
                flags.rawValue | D3D12_RESOURCE_FLAG_DENY_SHADER_RESOURCE.rawValue)
        }
        if shared {
            flags = D3D12_RESOURCE_FLAGS(
                flags.rawValue | D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS.rawValue)
        }
        let desc = D3D12_RESOURCE_DESC(
            Dimension: D3D12_RESOURCE_DIMENSION_TEXTURE2D, Alignment: 0, Width: UInt64(width),
            Height: UInt32(height), DepthOrArraySize: 1, MipLevels: 1, Format: stored,
            SampleDesc: DXGI_SAMPLE_DESC(Count: 1, Quality: 0),
            Layout: D3D12_TEXTURE_LAYOUT_UNKNOWN,
            Flags: flags)
        do {
            resource = unsafe try context.device.createCommittedResource(
                heapProperties: D3D12_HEAP_PROPERTIES(D3D12_HEAP_TYPE_DEFAULT),
                // A window that draws with Vulkan imports a shared one.
                heapFlags: shared ? D3D12_HEAP_FLAG_SHARED : D3D12_HEAP_FLAG_NONE, desc: desc,
                initialResourceState: D3D12_RESOURCE_STATE_COMMON, optimizedClearValue: nil)
        } catch {
            throw .allocationFailed(
                label: descriptor.label, bytes: width * height * format.bytesPerPixel)
        }
        let pool = depth ? context.depthTargets : context.renderTargets
        // A failed initializer runs no deinit, so a descriptor taken before
        // a later allocation fails goes back here.
        let shaderIndex = sampled ? try context.shaderResources.allocate() : nil
        do {
            view = try pool.allocate()
        } catch {
            if let shaderIndex { context.shaderResources.release(shaderIndex) }
            throw error
        }
        if depth {
            var desc = D3D12_DEPTH_STENCIL_VIEW_DESC()
            desc.Format = format.target
            desc.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2D
            unsafe context.device.createDepthStencilView(
                resource: resource.pointer, desc: &desc, destDescriptor: pool.handle(view))
        } else {
            var desc = D3D12_RENDER_TARGET_VIEW_DESC()
            desc.Format = format.target
            desc.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2D
            unsafe context.device.createRenderTargetView(
                resource: resource.pointer, desc: &desc, destDescriptor: pool.handle(view))
        }
        if let index = shaderIndex {
            var desc = D3D12_SHADER_RESOURCE_VIEW_DESC()
            desc.Format = format.shader
            desc.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D
            desc.Shader4ComponentMapping = 0x1688  // D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING
            desc.Texture2D.MipLevels = 1
            unsafe context.device.createShaderResourceView(
                resource: resource.pointer, desc: &desc,
                destDescriptor: context.shaderResources.handle(index))
            shaderView = index
        } else {
            shaderView = nil
        }
    }

    /// A swap chain's buffer, which the swap chain allocated. Flip-model
    /// buffers hold BGRA8 without an sRGB format, so the view writes them
    /// as sRGB. A buffer starts in the present state, which is the common
    /// state.
    init(_ context: Context, presenting resource: consuming D3D12.Resource, width: Int, height: Int)
        throws(GPUError)
    {
        self.context = context
        format = .bgra8UnormSrgb
        stored = DXGI_FORMAT_B8G8R8A8_UNORM
        sampled = false
        shared = false
        self.width = width
        self.height = height
        shaderView = nil
        view = try context.renderTargets.allocate()
        self.resource = resource
        var desc = D3D12_RENDER_TARGET_VIEW_DESC()
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM_SRGB
        desc.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2D
        unsafe context.device.createRenderTargetView(
            resource: self.resource.pointer, desc: &desc,
            destDescriptor: context.renderTargets.handle(view))
    }

    var target: D3D12_CPU_DESCRIPTOR_HANDLE {
        (format.isDepth ? context.depthTargets : context.renderTargets).handle(view)
    }

    deinit {
        (format.isDepth ? context.depthTargets : context.renderTargets).release(view)
        if let shaderView { context.shaderResources.release(shaderView) }
    }
}
#endif
