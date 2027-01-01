package import FrameExecution
internal import BitmeadowGraphics
internal import WebGPUC

/// A `WGPUTexture` that frames draw into or sample.
///
/// The browser frees a texture's memory once its last submission has finished,
/// when told that nobody uses it any more. So whoever records work with an
/// image keeps it until that work is submitted.
package final class WebGPUImage {
    /// The `WGPUTexture`, alive while this object is.
    package let texture: OpaquePointer
    package let width: Int
    package let height: Int
    let format: WGPUTextureFormat
    let view: WGPUTextureView
    /// Whether its pixels go with this object. A lender keeps its own.
    private let isOwned: Bool
    /// What a pass samples the image through, made when one first does.
    private var sampled: WGPUBindGroup?

    private init(_ texture: WGPUTexture, isOwned: Bool) {
        self.texture = texture
        self.isOwned = isOwned
        width = Int(wgpuTextureGetWidth(texture))
        height = Int(wgpuTextureGetHeight(texture))
        format = wgpuTextureGetFormat(texture)
        view = wgpuTextureCreateView(texture, nil)
    }

    /// Takes over a reference to a texture whose pixels are someone else's.
    package convenience init(adopting texture: OpaquePointer) {
        self.init(texture, isOwned: false)
    }

    /// Takes a reference of its own to a texture whose pixels are someone
    /// else's.
    package convenience init(borrowing texture: OpaquePointer) {
        wgpuTextureAddRef(texture)
        self.init(adopting: texture)
    }

    /// An image of the device's memory with the pixels of `size`, which passes
    /// draw into and sample, and which can be written and read. The browser
    /// reports a device without room for it later, as an error of the page's.
    package convenience init(_ size: CompositionFormat, on device: OpaquePointer) {
        self.init(
            device: device, width: size.width, height: size.height,
            format: size.range == .standard
                ? WGPUTextureFormat_RGBA8Unorm : WGPUTextureFormat_RGBA16Float,
            usage: WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding
                | WGPUTextureUsage_CopyDst | WGPUTextureUsage_CopySrc)
    }

    /// An image that holds `table`.
    convenience init(_ table: FinalPassParameters.Table, on device: WGPUDevice, _ queue: WGPUQueue)
    {
        self.init(
            device: device, width: Int32(table.width), height: Int32(table.height),
            format: WGPUTextureFormat_RGBA16Float,
            usage: WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst)
        var destination = WGPUTexelCopyTextureInfo()
        destination.texture = texture
        var layout = WGPUTexelCopyBufferLayout()
        layout.bytesPerRow = UInt32(table.width * 8)
        layout.rowsPerImage = UInt32(table.height)
        var size = WGPUExtent3D(
            width: UInt32(table.width), height: UInt32(table.height), depthOrArrayLayers: 1)
        table.halves.withUnsafeBytes {
            wgpuQueueWriteTexture(queue, &destination, $0.baseAddress, $0.count, &layout, &size)
        }
    }

    private convenience init(
        device: WGPUDevice, width: Int32, height: Int32, format: WGPUTextureFormat,
        usage: WGPUTextureUsage
    ) {
        var info = WGPUTextureDescriptor()
        info.usage = usage
        info.dimension = WGPUTextureDimension_2D
        info.size = WGPUExtent3D(
            width: UInt32(width), height: UInt32(height), depthOrArrayLayers: 1)
        info.format = format
        info.mipLevelCount = 1
        info.sampleCount = 1
        self.init(wgpuDeviceCreateTexture(device, &info), isOwned: true)
    }

    deinit {
        if let sampled { wgpuBindGroupRelease(sampled) }
        wgpuTextureViewRelease(view)
        if isOwned { wgpuTextureDestroy(texture) }
        wgpuTextureRelease(texture)
    }

    /// What a pass samples the image through.
    func sampled(_ make: (WGPUTextureView) -> WGPUBindGroup) -> WGPUBindGroup {
        if let sampled { return sampled }
        let made = make(view)
        sampled = made
        return made
    }
}
