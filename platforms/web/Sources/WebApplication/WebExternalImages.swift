import CompositionWebGPU
import NucleusUI
import SkiaGraphiteBridge
import WebImages

/// The latest frame supplied by each view, keyed by the window's surface ID.
@MainActor
final class WebExternalImages: WebImageService {
    struct Lent {
        let frame: WebImageFrame
        #if !NUCLEUS_WASM_PTHREADS
        let image: WebGPUImage
        #endif
        /// Tells it from every other frame.
        let generation: UInt64
    }

    private(set) var frames: [UInt64: Lent] = [:]
    private var nextID: UInt64 = 1
    /// What the next frame is told from the others by.
    private(set) var nextGeneration: UInt64 = 1
    private var current: WebWindowDevice?
    private var observers: [@MainActor () -> Bool] = []

    var device: WebWindowDevice? {
        #if NUCLEUS_WASM_PTHREADS
        if current == nil { current = WebWindowDevice() }
        #else
        if current == nil, let handle = webDevice() {
            current = WebWindowDevice(retaining: OpaquePointer(handle))
        }
        #endif
        return current
    }

    func makeSurface() -> UInt64 {
        defer { nextID += 1 }
        return nextID
    }

    func releaseSurface(_ surfaceID: UInt64) {
        #if NUCLEUS_WASM_PTHREADS
        frames.removeValue(forKey: surfaceID)
        #else
        frames.removeValue(forKey: surfaceID)?.frame.onRelease()
        #endif
    }

    func present(_ frame: WebImageFrame, on surfaceID: UInt64) {
        #if NUCLEUS_WASM_PTHREADS
        frames[surfaceID] = Lent(frame: frame, generation: nextGeneration)
        nextGeneration += 1
        #else
        let lent = Lent(
            frame: frame, image: WebGPUImage(borrowing: frame.texture), generation: nextGeneration)
        nextGeneration += 1
        frames.updateValue(lent, forKey: surfaceID)?.frame.onRelease()
        #endif
    }

    func whenDeviceIsLost(_ body: @escaping @MainActor () -> Bool) { observers.append(body) }

    /// Everything here belongs to the lost device. Views draw again once the
    /// page opens another.
    func deviceWasLost() {
        current = nil
        #if NUCLEUS_WASM_PTHREADS
        frames.removeAll()
        #else
        let lost = frames
        frames = [:]
        for lent in lost.values { lent.frame.onRelease() }
        #endif
        let notified = observers
        observers = []
        observers += notified.filter { $0() }
    }

    #if !NUCLEUS_WASM_PTHREADS
    /// The image a surface shows, for this composition.
    func image(_ surfaceID: UInt64) -> WebGPUImage? { frames[surfaceID]?.image }

    /// Which frame each surface shows.
    var generations: [UInt64: UInt64] { frames.mapValues(\.generation) }
    #endif
}

#if NUCLEUS_WASM_PTHREADS
extension WebExternalImages.Lent: Sendable {}
#endif
