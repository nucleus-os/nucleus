#if os(Windows)
internal import GPUViewLifecycle
public import BitmeadowGPU
internal import BitmeadowUI
internal import Synchronization
internal import WindowsImages

/// The device a `GPUView` draws with: the platform's own, so its features stay
/// in reach.
public typealias GPUViewDevice = VulkanDevice

typealias GPUViewTarget = WindowsWindowDevice

func openDevice(for target: GPUViewTarget, shaders: GPUViewShaders) throws -> GPUViewDevice {
    try VulkanDevice(
        deviceUUID: target.uuid, shaders: try shaders.load(),
        uniformBuffers: shaders.uniformBuffers, storageBuffers: shaders.storageBuffers)
}

extension VulkanDevice {
    mutating func makeLentTexture(_ descriptor: TextureDescriptor) throws -> GPUTexture {
        try makeTexture(descriptor)
    }
}

/// Lends an image to the window by its memory's handle.
@MainActor
final class GPUViewLoan {
    /// The window returns an image from its render thread.
    private final class Loan: Sendable {
        let isOver = Atomic(false)
    }

    /// The image's current or last loan.
    private var loan: Loan?

    init(of texture: borrowing GPUTexture, on device: borrowing GPUViewDevice) throws {}

    /// Whether the window will not sample the image again.
    var isReturned: Bool { loan?.isOver.load(ordering: .acquiring) ?? true }

    /// Whether the GPU has finished drawing the image.
    func isDrawn(_ texture: borrowing GPUTexture, on device: borrowing GPUViewDevice) -> Bool {
        device.hasCompletedWork(on: texture)
    }

    func didSubmit(on device: borrowing GPUViewDevice) {}

    func present(
        _ texture: borrowing GPUTexture, from device: borrowing GPUViewDevice,
        on viewport: ExternalImageView
    ) throws {
        guard let window = viewport.sharedImageService?.device else {
            throw ExternalImageError.unavailable
        }
        let info = texture.info
        let loan = Loan()
        try unsafe device.withPresentationImage(texture) { memory, timeline, drawn, owner in
            try unsafe viewport.present(
                SharedImageFrame(
                    width: info.width, height: info.height, memory: memory, timeline: timeline,
                    drawn: drawn, owner: owner,
                    onRelease: { loan.isOver.store(true, ordering: .releasing) }),
                from: window)
        }
        self.loan = loan
    }
}

extension ExternalImageView {
    /// Where this view's window takes frames.
    var gpuViewHost: GPUViewHost<GPUViewTarget> {
        guard let service = sharedImageService, service.isSupported else { return .unavailable }
        // The render thread chooses the device once the first window shows.
        guard let device = service.device, window?.surfaceAssociation != nil else {
            return .pending
        }
        guard let size = pixelSize else { return .empty }
        return .ready(device, size)
    }
}
#endif
