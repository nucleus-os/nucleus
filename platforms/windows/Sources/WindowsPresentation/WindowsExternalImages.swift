// The Windows host's external-image surfaces. A surface is a client surface of
// the shared render core, which lives on the render thread, so frames travel
// there with everything else the UI sends.
#if os(Windows)
import BitmeadowUI
import WindowsImages

@MainActor
final class WindowsExternalImages: SharedImageService {
    private let bridge: WindowsRenderBridge
    private var nextID: UInt64 = 1
    private var observers: [@MainActor () -> Bool] = []
    private(set) var device: WindowsWindowDevice?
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

    func present(
        _ frame: SharedImageFrame, from origin: WindowsWindowDevice, on surfaceID: UInt64
    ) -> Bool {
        guard surfaceID != 0, origin == device else { return false }
        return unsafe bridge.send(.show(surfaceID, frame, from: origin))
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
