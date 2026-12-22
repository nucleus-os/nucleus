import NucleusUI
import RendererD3D12
import WindowsImages

struct Unavailable: Error {
    let what: String
}

/// The Windows host's image service without its render thread.
@MainActor
final class Images: D3D12ExternalImageService {
    private let show: (UInt64, D3D12ClientImage) -> Bool
    private let release: (UInt64) -> Void
    private var nextID: UInt64 = 1
    let device: D3D12WindowDevice?
    let isSupported = true

    init(
        adapter: UInt64, show: @escaping (UInt64, D3D12ClientImage) -> Bool,
        release: @escaping (UInt64) -> Void
    ) {
        device = D3D12WindowDevice(adapter: adapter, generation: 1)
        self.show = show
        self.release = release
    }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) { release(surfaceID) }

    func whenDeviceChanges(_ action: @escaping @MainActor () -> Bool) {}

    func present(_ frame: D3D12ImageFrame, from device: D3D12WindowDevice, on surfaceID: UInt64)
        -> Bool
    {
        show(
            surfaceID,
            unsafe D3D12ClientImage(
                width: frame.width, height: frame.height, texture: frame.texture,
                ready: .init(fence: frame.drawn.fence, value: frame.drawn.value),
                returned: .init(fence: frame.returned.fence, value: frame.returned.value)))
    }
}
