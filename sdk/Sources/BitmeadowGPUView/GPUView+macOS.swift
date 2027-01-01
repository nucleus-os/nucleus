#if os(macOS)
internal import GPUViewLifecycle
internal import Metal
public import BitmeadowGPU
internal import BitmeadowMetal
internal import BitmeadowUI

/// The device a `GPUView` draws with: the platform's own, so its features stay
/// in reach.
public typealias GPUViewDevice = MetalDevice

/// The device a window's renderer composites on.
struct GPUViewTarget: Equatable, Sendable {
    let device: any MTLDevice

    static func == (a: Self, b: Self) -> Bool { a.device.registryID == b.device.registryID }
}

func openDevice(for target: GPUViewTarget, shaders: GPUViewShaders) throws -> GPUViewDevice {
    try MetalDevice(device: target.device, shaders: shaders.load())
}

extension MetalDevice {
    mutating func makeLentTexture(_ descriptor: TextureDescriptor) throws -> GPUTexture {
        try makeTexture(descriptor)
    }
}

/// Lends an image to the window, ordered by a shared event.
@MainActor
final class GPUViewLoan {
    /// The image without its sRGB encoding. The window blends stored values,
    /// so sampling must not decode them.
    private let stored: any MTLTexture
    private let event: any MTLSharedEvent
    /// The last value `event` was asked to reach.
    private var value: UInt64 = 0
    /// The frame that last drew the image.
    private var frame: UInt64 = 0

    init(of texture: borrowing GPUTexture, on device: borrowing GPUViewDevice) throws {
        guard
            let stored = device.presentationTexture(texture)
                .makeTextureView(pixelFormat: .bgra8Unorm),
            let event = device.device.makeSharedEvent()
        else { throw GPUError.allocationFailed(label: "GPUView image", bytes: 0) }
        self.stored = stored
        self.event = event
    }

    /// Whether the window will not sample the image again.
    var isReturned: Bool { event.signaledValue >= value }

    /// Whether the GPU has finished drawing the image.
    func isDrawn(_ texture: borrowing GPUTexture, on device: borrowing GPUViewDevice) -> Bool {
        device.hasCompleted(frame: frame)
    }

    func didSubmit(on device: borrowing GPUViewDevice) { frame = device.submittedFrame }

    func present(
        _ texture: borrowing GPUTexture, from device: borrowing GPUViewDevice,
        on viewport: ExternalImageView
    ) throws {
        value += 1
        let ready = value
        device.signalPresentationReady(event, value: ready)
        try viewport.present(
            MetalImageFrame(
                texture: stored, event: event, readyValue: ready, releaseValue: ready + 1))
        value = ready + 1
    }
}

extension ExternalImageView {
    /// Where this view's window takes frames.
    var gpuViewHost: GPUViewHost<GPUViewTarget> {
        guard let device = metalDevice else { return .unavailable }
        guard window?.surfaceAssociation != nil else { return .pending }
        guard let size = pixelSize else { return .empty }
        return .ready(GPUViewTarget(device: device), size)
    }
}
#endif
