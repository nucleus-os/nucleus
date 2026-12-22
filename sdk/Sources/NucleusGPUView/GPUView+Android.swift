#if os(Android)
internal import AndroidImages
internal import GPUViewLifecycle
public import NucleusGPU
internal import NucleusUI

/// The device a `GPUView` draws with: the platform's own, so its features stay
/// in reach.
public typealias GPUViewDevice = VulkanDevice

typealias GPUViewTarget = AndroidWindowDevice

func openDevice(for target: GPUViewTarget, shaders: GPUViewShaders) throws -> GPUViewDevice {
    try VulkanDevice(
        deviceUUID: target.uuid, shaders: try shaders.load(),
        uniformBuffers: shaders.uniformBuffers, storageBuffers: shaders.storageBuffers)
}

extension VulkanDevice {
    /// `VulkanDevice` traps when it is lost, so one that answers is healthy.
    borrowing func checkHealth() throws {}

    mutating func makeLentTexture(_ descriptor: TextureDescriptor) throws -> GPUTexture {
        try makeTexture(descriptor)
    }
}

/// Lends an image to the window as a hardware buffer.
@MainActor
final class GPUViewLoan {
    /// Whether the window will not sample the image again.
    private(set) var isReturned = true

    init(of texture: borrowing GPUTexture, on device: borrowing GPUViewDevice) throws {}

    /// Whether the GPU has finished drawing the image.
    func isDrawn(_ texture: borrowing GPUTexture, on device: borrowing GPUViewDevice) -> Bool {
        device.hasCompletedWork(on: texture)
    }

    func didSubmit(on device: borrowing GPUViewDevice) {}

    func present(
        _ texture: borrowing GPUTexture, from device: borrowing GPUViewDevice,
        on viewport: ExternalImageView
    ) throws {
        let info = texture.info
        try unsafe device.withPresentationImage(texture) { buffer, ready in
            try unsafe viewport.present(
                HardwareBufferFrame(
                    width: info.width, height: info.height, buffer: buffer, ready: ready,
                    onRelease: { self.isReturned = true }))
        }
        isReturned = false
    }
}

extension ExternalImageView {
    /// Where this view's window takes frames.
    var gpuViewHost: GPUViewHost<GPUViewTarget> {
        guard let service = hardwareBufferService else { return .unavailable }
        switch service.device {
        case .unsupported: return .unavailable
        case .pending: return .pending
        case .opened(let device):
            guard window?.surfaceAssociation != nil else { return .pending }
            guard let size = pixelSize else { return .empty }
            return .ready(device, size)
        }
    }
}
#endif
