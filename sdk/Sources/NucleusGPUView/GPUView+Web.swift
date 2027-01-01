#if arch(wasm32)
internal import GPUViewLifecycle
public import NucleusGPU
internal import NucleusUI
internal import WebImages

/// The device a `GPUView` draws with: the platform's own, so its features stay
/// in reach.
public typealias GPUViewDevice = WebGPUDevice

typealias GPUViewTarget = WebWindowDevice

#if !NUCLEUS_WASM_PTHREADS
func openDevice(for target: GPUViewTarget, shaders: GPUViewShaders) throws -> GPUViewDevice {
    try WebGPUDevice(
        device: target.handle, shaders: shaders.load(), uniformBuffers: shaders.uniformBuffers,
        storageBuffers: shaders.storageBuffers)
}

extension WebGPUDevice {
    mutating func makeLentTexture(_ descriptor: TextureDescriptor) throws -> GPUTexture {
        try makeTexture(descriptor)
    }
}

/// Lends an image to the window, which draws after it on the same queue.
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
        guard let window = viewport.webImageService?.device else {
            throw ExternalImageError.unavailable
        }
        guard let image = device.presentationTexture(texture) else {
            throw GPUError.invalidResource
        }
        try viewport.present(
            WebImageFrame(
                width: texture.info.width, height: texture.info.height, texture: image.handle,
                owner: image, onRelease: { self.isReturned = true }),
            from: window)
        isReturned = false
    }
}

#endif

extension ExternalImageView {
    /// Where this view's window takes frames.
    var gpuViewHost: GPUViewHost<GPUViewTarget> {
        guard let service = webImageService else { return .unavailable }
        // The page has no device while it replaces a lost one.
        guard let device = service.device, window?.surfaceAssociation != nil else {
            return .pending
        }
        guard let size = pixelSize else { return .empty }
        return .ready(device, size)
    }
}
#endif
