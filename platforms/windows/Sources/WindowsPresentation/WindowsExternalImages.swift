// The Windows host's external-image surfaces. A surface is a client surface of
// the shared render core, which lives on the render thread, so frames travel
// there with everything else the UI sends.
#if os(Windows)
import NucleusUI
import RendererD3D12
import WindowsImages

@MainActor
final class WindowsExternalImages: D3D12ExternalImageService {
    private let bridge: WindowsRenderBridge
    private var nextID: UInt64 = 1
    private var observers: [@MainActor () -> Bool] = []
    private(set) var device: D3D12WindowDevice?
    private(set) var isSupported = true

    init(bridge: WindowsRenderBridge) { self.bridge = bridge }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        guard surfaceID != 0 else { return }
        _ = bridge.send(.release(surfaceID))
    }

    func present(_ frame: D3D12ImageFrame, from origin: D3D12WindowDevice, on surfaceID: UInt64)
        -> Bool
    {
        guard surfaceID != 0, origin == device else { return false }
        let image = unsafe D3D12ClientImage(
            width: frame.width, height: frame.height, texture: frame.texture,
            ready: .init(fence: frame.drawn.fence, value: frame.drawn.value),
            returned: .init(fence: frame.returned.fence, value: frame.returned.value))
        return bridge.send(.show(surfaceID, image, from: origin))
    }

    func whenDeviceChanges(_ action: @escaping @MainActor () -> Bool) { observers.append(action) }

    func receive(_ change: WindowsReplies.DeviceChange) {
        switch change {
        case .lost: device = nil
        case .opened(let opened): (device, isSupported) = (opened, true)
        case .unsupported: (device, isSupported) = (nil, false)
        }
        // An observer may add another.
        let current = observers
        observers = []
        observers = current.filter { $0() } + observers
    }
}
#endif
