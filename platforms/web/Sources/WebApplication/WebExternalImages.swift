import NucleusUI
import SkiaGraphiteBridge
import WebImages

/// The frames applications lend the page's window. Compositing runs in one
/// call that also submits, so a frame goes back as soon as another replaces it.
@MainActor
final class WebExternalImages: WebImageService {
    private var frames: [UInt64: WebImageFrame] = [:]
    private var nextID: UInt64 = 1
    private var current: WebWindowDevice?
    private var observers: [@MainActor () -> Bool] = []

    var device: WebWindowDevice? {
        if current == nil, let handle = webWindowDevice() {
            current = WebWindowDevice(retaining: OpaquePointer(handle))
        }
        return current
    }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        frames.removeValue(forKey: surfaceID)?.onRelease()
    }

    func present(_ frame: WebImageFrame, on surfaceID: UInt64) {
        frames.updateValue(frame, forKey: surfaceID)?.onRelease()
    }

    func whenDeviceIsLost(_ body: @escaping @MainActor () -> Bool) { observers.append(body) }

    /// Everything here belongs to the lost device. Views draw again once the
    /// page opens another.
    func deviceWasLost() {
        current = nil
        let lost = frames
        frames = [:]
        for frame in lost.values { frame.onRelease() }
        let notified = observers
        observers = []
        observers += notified.filter { $0() }
    }

    /// The image a surface shows, for this composition.
    func image(_ surfaceID: UInt64) -> nucleus.skia.Image? {
        guard let frame = frames[surfaceID] else { return nil }
        let image = wrapWebTexture(
            UnsafeRawPointer(frame.texture), Int32(frame.width), Int32(frame.height))
        return image.isValid() ? image : nil
    }
}
