#if os(Windows)
internal import GPUViewLifecycle
public import NucleusGPU
internal import NucleusUI
internal import WindowsImages

/// The device a `GPUView` draws with: the platform's own, so its features stay
/// in reach. It draws on Direct3D 12 whichever path the window takes.
public typealias GPUViewDevice = D3D12Device

typealias GPUViewTarget = D3D12WindowDevice

func openDevice(for target: GPUViewTarget, shaders: GPUViewShaders) throws -> GPUViewDevice {
    try D3D12Device(
        adapter: target.adapter, shaders: shaders.load(), uniformBuffers: shaders.uniformBuffers,
        storageBuffers: shaders.storageBuffers)
}

extension D3D12Device {
    mutating func makeLentTexture(_ descriptor: TextureDescriptor) throws -> GPUTexture {
        try makeSharedTexture(descriptor)
    }
}

/// Lends an image to the window, ordered by fences.
@MainActor
final class GPUViewLoan {
    private let lender: D3D12Lender
    /// The frame that last drew the image.
    private var frame: UInt64 = 0

    init(of texture: borrowing GPUTexture, on device: borrowing GPUViewDevice) throws {
        lender = try D3D12Lender(texture, on: device)
    }

    /// Whether the window will not sample the image again.
    var isReturned: Bool { lender.isReturned }

    /// Whether the GPU has finished drawing the image.
    func isDrawn(_ texture: borrowing GPUTexture, on device: borrowing GPUViewDevice) -> Bool {
        device.hasCompleted(frame: frame)
    }

    func didSubmit(on device: borrowing GPUViewDevice) { frame = device.submittedFrame }

    func present(
        _ texture: borrowing GPUTexture, from device: borrowing GPUViewDevice,
        on viewport: ExternalImageView
    ) throws {
        guard let window = viewport.d3d12Service?.device else {
            throw ExternalImageError.unavailable
        }
        let drawn = unsafe device.submittedWork
        let returned = unsafe lender.lend()
        do {
            try unsafe viewport.present(
                D3D12ImageFrame(
                    width: texture.info.width, height: texture.info.height,
                    texture: lender.resource, drawn: (drawn.fence, drawn.value),
                    returned: (returned.fence, returned.value)),
                from: window)
        } catch {
            lender.takeBack()
            throw error
        }
    }
}

extension ExternalImageView {
    /// Where this view's window takes frames.
    var gpuViewHost: GPUViewHost<GPUViewTarget> {
        guard let service = d3d12Service, service.isSupported else { return .unavailable }
        // The render thread chooses the device once the first window shows.
        guard let device = service.device, window?.surfaceAssociation != nil else {
            return .pending
        }
        guard let size = pixelSize else { return .empty }
        return .ready(device, size)
    }
}
#endif
