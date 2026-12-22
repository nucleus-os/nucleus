internal import GPUCore
internal import WebGPUC

extension TextureFormat {
    var webGPU: WGPUTextureFormat {
        switch self {
        case .rgba8UnormSrgb: WGPUTextureFormat_RGBA8UnormSrgb
        case .rgba16Float: WGPUTextureFormat_RGBA16Float
        case .depth32Float: WGPUTextureFormat_Depth32Float
        default: WGPUTextureFormat_Undefined
        }
    }
}

final class Buffer {
    let handle: WGPUBuffer
    /// Rounded up, since bindings and queue writes need whole blocks.
    let length: Int

    init(_ context: Context, _ d: BufferDescriptor) throws(GPUError) {
        length = (max(d.size, 1) + 15) & ~15
        guard d.usage != .readback, UInt64(length) <= context.limits.maxBufferSize else {
            throw .invalidResource
        }
        let length = length
        let buffer = context.scoped(d.label) {
            d.label.withStringView { label in
                var info = WGPUBufferDescriptor()
                info.label = label
                info.usage =
                    WGPUBufferUsage_CopyDst | WGPUBufferUsage_Uniform | WGPUBufferUsage_Storage
                    | WGPUBufferUsage_Index
                info.size = UInt64(length)
                return wgpuDeviceCreateBuffer(context.device, &info)
            }
        }
        guard let buffer else { throw .allocationFailed(label: d.label, bytes: length) }
        handle = buffer
    }

    // Submitted work keeps its memory until it completes.
    deinit {
        wgpuBufferDestroy(handle)
        wgpuBufferRelease(handle)
    }
}

/// A texture and the view passes draw through. The window holds the one it
/// shows, so replacing a view's images cannot free it early.
package final class Texture {
    package let handle: OpaquePointer
    let view: WGPUTextureView
    let format: TextureFormat
    let width: Int
    let height: Int
    let sampled: Bool
    /// The last frame that used the texture.
    var lastUse: UInt64 = 0
    /// A pass stored its contents for later ones.
    var stored = false

    init(_ context: Context, _ d: TextureDescriptor) throws(GPUError) {
        let format = d.format.webGPU
        guard format != WGPUTextureFormat_Undefined, d.dimension == .d2, d.depth == 1,
            d.mipLevels == 1, d.sampleCount == 1, !d.cpuAccess, d.usage.contains(.renderTarget),
            !d.usage.contains(.storage), d.width > 0, d.height > 0,
            max(d.width, d.height) <= Int(context.limits.maxTextureDimension2D)
        else { throw .invalidResource }
        // The window blends encoded values, so it samples the stored ones. Only
        // drawing goes through the format that encodes.
        let storage =
            d.format == .rgba8UnormSrgb ? WGPUTextureFormat_RGBA8Unorm : format
        let texture = context.scoped(d.label) {
            d.label.withStringView { label in
                withUnsafePointer(to: format) { viewFormat in
                    var info = WGPUTextureDescriptor()
                    info.label = label
                    info.usage = WGPUTextureUsage_RenderAttachment
                    if d.usage.contains(.sampled) { info.usage |= WGPUTextureUsage_TextureBinding }
                    info.dimension = WGPUTextureDimension_2D
                    info.size = WGPUExtent3D(
                        width: UInt32(d.width), height: UInt32(d.height), depthOrArrayLayers: 1)
                    info.format = storage
                    info.mipLevelCount = 1
                    info.sampleCount = 1
                    if storage != format {
                        info.viewFormatCount = 1
                        info.viewFormats = viewFormat
                    }
                    return wgpuDeviceCreateTexture(context.device, &info)
                }
            }
        }
        guard let texture else {
            throw .allocationFailed(
                label: d.label, bytes: d.width * d.height * d.format.bytesPerPixel)
        }
        let view = context.scoped(d.label) {
            var info = WGPUTextureViewDescriptor()
            info.format = format
            info.dimension = WGPUTextureViewDimension_2D
            info.mipLevelCount = 1
            info.arrayLayerCount = 1
            return wgpuTextureCreateView(texture, &info)
        }
        guard let view else {
            wgpuTextureRelease(texture)
            throw .invalidResource
        }
        handle = texture
        self.view = view
        self.format = d.format
        width = d.width
        height = d.height
        sampled = d.usage.contains(.sampled)
    }

    deinit {
        wgpuTextureViewRelease(view)
        wgpuTextureDestroy(handle)
        wgpuTextureRelease(handle)
    }
}
