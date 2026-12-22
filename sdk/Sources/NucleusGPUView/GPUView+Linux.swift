#if os(Linux)
internal import GPUViewLifecycle
internal import NucleusDmaBuf
public import NucleusGPU
internal import NucleusUI

/// The device a `GPUView` draws with: the platform's own, so its features stay
/// in reach.
public typealias GPUViewDevice = VulkanDevice

typealias GPUViewTarget = DmaBufTarget

func openDevice(for target: GPUViewTarget, shaders: GPUViewShaders) throws -> GPUViewDevice {
    try VulkanDevice(
        renderDevice: target.renderDevice,
        modifiers: target.formats.filter { $0.fourcc == VulkanDevice.argb8888 }.map(\.modifier),
        shaders: try shaders.load(), uniformBuffers: shaders.uniformBuffers,
        storageBuffers: shaders.storageBuffers)
}

extension VulkanDevice {
    /// `VulkanDevice` traps when it is lost, so one that answers is healthy.
    borrowing func checkHealth() throws {}
}

extension VulkanDevice {
    mutating func makeLentTexture(_ descriptor: TextureDescriptor) throws -> GPUTexture {
        try makeTexture(descriptor)
    }
}

/// Lends an image to the window as a DMA-BUF.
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
        try device.withPresentationImage(texture) { descriptor, modifier, planes, fence in
            try viewport.present(
                DmaBufImageFrame(
                    width: info.width, height: info.height,
                    format: DmaBufFormat(fourcc: VulkanDevice.argb8888, modifier: modifier),
                    planes: planes.map {
                        DmaBufImagePlane(
                            fileDescriptor: descriptor, offset: $0.offset, rowPitch: $0.rowPitch)
                    },
                    acquireFence: fence, onRelease: { self.isReturned = true }))
        }
        isReturned = false
    }
}

extension ExternalImageView {
    /// Where this view's window takes frames.
    var gpuViewHost: GPUViewHost<GPUViewTarget> {
        guard let target = dmaBufTarget else { return .unavailable }
        // The window's renderer lists no formats until it is running.
        guard !target.formats.isEmpty, window?.surfaceAssociation != nil else { return .pending }
        guard let size = pixelSize else { return .empty }
        return .ready(target, size)
    }
}
#endif
