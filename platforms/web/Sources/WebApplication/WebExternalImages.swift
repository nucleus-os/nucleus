import CompositionWebGPU
import NucleusUI
import SkiaGraphiteBridge
import WebImages

/// The frames applications lend the page's window. Compositing runs in one
/// call that also submits, so a frame goes back as soon as another replaces it.
@MainActor
final class WebExternalImages: WebImageService {
    private struct Lent {
        let frame: WebImageFrame
        let image: WebGPUImage
        /// Tells it from every other frame.
        let generation: UInt64
    }

    private var frames: [UInt64: Lent] = [:]
    private var nextID: UInt64 = 1
    /// What the next frame is told from the others by.
    private(set) var nextGeneration: UInt64 = 1
    private var current: WebWindowDevice?
    private var observers: [@MainActor () -> Bool] = []

    var device: WebWindowDevice? {
        if current == nil, let handle = webDevice() {
            current = WebWindowDevice(retaining: OpaquePointer(handle))
        }
        return current
    }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        frames.removeValue(forKey: surfaceID)?.frame.onRelease()
    }

    func present(_ frame: WebImageFrame, on surfaceID: UInt64) {
        let lent = Lent(
            frame: frame, image: WebGPUImage(borrowing: frame.texture), generation: nextGeneration)
        nextGeneration += 1
        frames.updateValue(lent, forKey: surfaceID)?.frame.onRelease()
    }

    func whenDeviceIsLost(_ body: @escaping @MainActor () -> Bool) { observers.append(body) }

    /// Everything here belongs to the lost device. Views draw again once the
    /// page opens another.
    func deviceWasLost() {
        current = nil
        let lost = frames
        frames = [:]
        for lent in lost.values { lent.frame.onRelease() }
        let notified = observers
        observers = []
        observers += notified.filter { $0() }
    }

    /// The image a surface shows, for this composition.
    func image(_ surfaceID: UInt64) -> WebGPUImage? { frames[surfaceID]?.image }

    /// Which frame each surface shows.
    var generations: [UInt64: UInt64] { frames.mapValues(\.generation) }
}
