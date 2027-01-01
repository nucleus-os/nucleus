import BitmeadowUI
import WindowsImages

struct Unavailable: Error {
    let what: String
}

/// The Windows host's image service without its render thread. It passes each
/// frame on and keeps none.
@MainActor
@safe final class Images: SharedImageService {
    private let show: (UInt64, SharedImageFrame) -> Bool
    private let release: (UInt64) -> Void
    private var nextID: UInt64 = 1
    let device: WindowsWindowDevice?
    let isSupported = true

    init(
        uuid: [UInt8], show: @escaping (UInt64, SharedImageFrame) -> Bool,
        release: @escaping (UInt64) -> Void
    ) {
        device = WindowsWindowDevice(uuid: uuid, generation: 1)
        unsafe self.show = show
        self.release = release
    }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) { release(surfaceID) }

    func whenDeviceChanges(_ action: @escaping @MainActor () -> Bool) {}

    func present(_ frame: SharedImageFrame, from device: WindowsWindowDevice, on surfaceID: UInt64)
        -> Bool
    {
        unsafe show(surfaceID, frame)
    }
}
